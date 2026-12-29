//! Makes a PDF smaller in place. Text, fonts, links, tags and attachments are kept as they are:
//! the same objects are packed tighter, and only pictures may lose detail.
use crate::Res;
use flate2::read::ZlibDecoder;
use image::{imageops, DynamicImage, ImageDecoder};
use jpeg_encoder::{ColorType, Encoder, SamplingFactor};
use lopdf::{Dictionary, Document, Object, ObjectId, Stream};
use rayon::prelude::*;
use std::collections::{BTreeMap, HashMap};
use std::io::Read;

/// The most a compressed stream may unpack to, so that a hostile file can't fill the memory.
const MOST: usize = 400_000_000;
/// Objects in one object stream. A reader has to unpack all of them to see one.
const TOGETHER: usize = 400;

/// `level` 0 keeps everything. 1 leaves out what only the program that made the file reads. 2 leaves out the tags for
/// screen readers too. `gentle` is how much detail pictures keep, from 1 for print to 0 for a screen, or "keep".
/// `effort` is "quick", or "best" for a few percent less in many times the time.
pub fn shrink(i: &str, o: &str, level: &str, gentle: &str, effort: &str) -> Res<()> {
    let deflate = if effort == "best" { tight } else { quick };
    let mut doc = Document::load(i)?;
    if doc.is_encrypted() || doc.was_encrypted() {
        return Err("encrypted".into());
    }
    let pages = doc.get_pages().len();
    if pages == 0 || doc.trailer.get(b"Root").is_err() {
        return Err("no pages".into());
    }
    let level: u8 = level.parse()?;
    if level > 0 {
        strip(&mut doc, level);
    }
    doc.prune_objects();
    if gentle != "keep" {
        pictures(&mut doc, gentle.parse::<f64>()?.clamp(0.0, 1.0), deflate);
    }
    merge(&mut doc);
    doc.prune_objects();
    doc.renumber_objects();
    pack(&mut doc, deflate);
    std::fs::write(o, file(&doc, deflate)?)?;
    Ok(())
}

fn strip(doc: &mut Document, level: u8) {
    let clean = |d: &mut Dictionary| {
        for key in [&b"PieceInfo"[..], b"Thumb", b"Metadata"] {
            d.remove(key);
        }
        if level > 1 {
            for key in [&b"StructTreeRoot"[..], b"MarkInfo", b"StructParents", b"StructParent"] {
                d.remove(key);
            }
        }
    };
    for object in doc.objects.values_mut() {
        match object {
            Object::Dictionary(d) => clean(d),
            Object::Stream(s) => clean(&mut s.dict),
            _ => {}
        }
    }
}

// MARK: Packing

fn names(s: &Stream) -> Vec<Vec<u8>> {
    s.filters().map(|f| f.iter().map(|n| n.to_vec()).collect()).unwrap_or_default()
}

fn inflate(data: &[u8]) -> Option<Vec<u8>> {
    let mut out = vec![];
    ZlibDecoder::new(data).take(MOST as u64 + 1).read_to_end(&mut out).ok()?;
    (out.len() <= MOST).then_some(out)
}

type Deflate = fn(&[u8]) -> Vec<u8>;

fn quick(data: &[u8]) -> Vec<u8> {
    let mut e = flate2::write::ZlibEncoder::new(vec![], flate2::Compression::best());
    let _ = std::io::Write::write_all(&mut e, data);
    e.finish().unwrap_or_default()
}

fn tight(data: &[u8]) -> Vec<u8> {
    let quick = quick(data);
    // Slow, so only where that takes a second at most.
    if data.len() > 1_000_000 {
        return quick;
    }
    let mut best = vec![];
    match zopfli::compress(zopfli::Options::default(), zopfli::Format::Zlib, data, &mut best) {
        Ok(()) if best.len() < quick.len() => best,
        _ => quick,
    }
}

fn pack(doc: &mut Document, deflate: Deflate) {
    doc.objects.par_iter_mut().for_each(|(_, object)| {
        let Object::Stream(s) = object else { return };
        let filters = names(s);
        if filters.is_empty() && !s.dict.has(b"Filter") && !s.dict.has(b"F") {
            let packed = deflate(&s.content);
            if packed.len() + 24 < s.content.len() {
                s.dict.set("Filter", "FlateDecode");
                s.dict.remove(b"DecodeParms");
                s.set_content(packed);
            }
        } else if filters.first().is_some_and(|f| f == b"FlateDecode") {
            // What is inside stays as it was, so the other filters and their settings still hold.
            if let Some(packed) = inflate(&s.content).map(|raw| deflate(&raw)) {
                if packed.len() < s.content.len() {
                    s.set_content(packed);
                }
            }
        } else if !filters.is_empty() && !s.dict.has(b"DecodeParms") && filters.iter().all(|f| [&b"LZWDecode"[..], b"ASCII85Decode", b"ASCIIHexDecode"].contains(&&f[..])) {
            if let Ok(raw) = s.get_plain_content_with_limit(MOST) {
                let packed = deflate(&raw);
                if !raw.is_empty() && packed.len() < s.content.len() {
                    s.dict.set("Filter", "FlateDecode");
                    s.set_content(packed);
                }
            }
        }
    });
}

/// Fonts and pictures that are in the file more than once are kept once.
fn merge(doc: &mut Document) {
    for _ in 0..4 {
        let mut seen: HashMap<Vec<u8>, ObjectId> = HashMap::new();
        let mut same: HashMap<ObjectId, ObjectId> = HashMap::new();
        for (&id, object) in &doc.objects {
            let shared = match object {
                Object::Stream(s) => !s.dict.has(b"StructParent") && !s.dict.has(b"StructParents"),
                Object::Dictionary(d) => d.get_type().is_ok_and(|t| [&b"Font"[..], b"FontDescriptor", b"ExtGState"].contains(&t)),
                _ => false,
            };
            let mut key = vec![];
            if !shared || lopdf::Writer::write_object(&mut key, object).is_err() {
                continue;
            }
            match seen.get(&key) {
                Some(&first) => _ = same.insert(id, first),
                None => _ = seen.insert(key, id),
            }
        }
        if same.is_empty() {
            return;
        }
        doc.objects.retain(|id, _| !same.contains_key(id));
        for object in doc.objects.values_mut() {
            point(object, &same);
        }
    }
}

fn point(object: &mut Object, to: &HashMap<ObjectId, ObjectId>) {
    match object {
        Object::Reference(id) => {
            if let Some(&new) = to.get(id) {
                *id = new;
            }
        }
        Object::Array(a) => a.iter_mut().for_each(|x| point(x, to)),
        Object::Dictionary(d) => d.iter_mut().for_each(|(_, x)| point(x, to)),
        Object::Stream(s) => s.dict.iter_mut().for_each(|(_, x)| point(x, to)),
        _ => {}
    }
}

/// The whole file, with the small objects packed together (PDF 1.5).
fn file(doc: &Document, deflate: Deflate) -> Res<Vec<u8>> {
    let version = if doc.version.as_str() < "1.5" { "1.5" } else { &doc.version };
    let mut out = format!("%PDF-{version}\n").into_bytes();
    out.extend(b"%\xE2\xE3\xCF\xD3\n");
    // For each object number: its kind, then where it is.
    let mut places: BTreeMap<u32, (u8, u32, u16)> = BTreeMap::from([(0, (0, 0, 65535))]);
    let add = |out: &mut Vec<u8>, places: &mut BTreeMap<u32, (u8, u32, u16)>, id: u32, object: &Object| -> Res<()> {
        places.insert(id, (1, u32::try_from(out.len())?, 0));
        out.extend(format!("{id} 0 obj\n").as_bytes());
        lopdf::Writer::write_object(out, object)?;
        out.extend(b"\nendobj\n");
        Ok(())
    };
    let mut small = vec![];
    for (&(id, generation), object) in &doc.objects {
        if generation != 0 {
            return Err("generations".into());
        }
        if let Object::Stream(s) = object {
            if s.dict.has_type(b"ObjStm") || s.dict.has_type(b"XRef") {
                continue;
            }
            add(&mut out, &mut places, id, object)?;
        } else {
            small.push((id, object));
        }
    }
    let mut next = doc.objects.keys().map(|k| k.0).max().unwrap_or(0);
    // Objects of one kind look alike, and alike packs better together.
    small.sort_by_key(|(id, object)| (object.type_name().map(<[u8]>::to_vec).unwrap_or_default(), *id));
    let packs: Vec<_> = small
        .par_chunks(TOGETHER)
        .map(|part| {
            let (mut table, mut body) = (String::new(), vec![]);
            for (id, object) in part {
                table += &format!("{id} {} ", body.len());
                let _ = lopdf::Writer::write_object(&mut body, object);
                body.push(b' ');
            }
            let first = table.len() as i64;
            let mut dict = Dictionary::new();
            dict.set("Type", "ObjStm");
            dict.set("N", part.len() as i64);
            dict.set("First", first);
            dict.set("Filter", "FlateDecode");
            Object::Stream(Stream::new(dict, deflate(&[table.into_bytes(), body].concat())))
        })
        .collect();
    for (part, object) in small.chunks(TOGETHER).zip(&packs) {
        next += 1;
        for (n, (id, _)) in part.iter().enumerate() {
            places.insert(*id, (2, next, n as u16));
        }
        add(&mut out, &mut places, next, object)?;
    }

    next += 1;
    let start = u32::try_from(out.len())?;
    places.insert(next, (1, start, 0));
    // Each row as the difference to the one above, which packs to almost nothing.
    let (mut rows, mut above) = (vec![], [0u8; 7]);
    for id in 0..=next {
        let (kind, a, b) = places.get(&id).copied().unwrap_or((0, 0, 0));
        let (a, b) = (a.to_be_bytes(), b.to_be_bytes());
        let row = [kind, a[0], a[1], a[2], a[3], b[0], b[1]];
        rows.push(2);
        rows.extend(row.iter().zip(above).map(|(x, y)| x.wrapping_sub(y)));
        above = row;
    }
    let mut dict = Dictionary::new();
    for key in [&b"Root"[..], b"Info", b"ID"] {
        if let Ok(value) = doc.trailer.get(key) {
            dict.set(key, value.clone());
        }
    }
    dict.set("Type", "XRef");
    dict.set("Size", i64::from(next) + 1);
    dict.set("W", vec![1.into(), 4.into(), 2.into()]);
    dict.set("Filter", "FlateDecode");
    let mut how = Dictionary::new();
    how.set("Predictor", 12);
    how.set("Columns", 7);
    dict.set("DecodeParms", how);
    add(&mut out, &mut places, next, &Object::Stream(Stream::new(dict, deflate(&rows))))?;
    out.extend(format!("startxref\n{start}\n%%EOF\n").as_bytes());
    Ok(out)
}

// MARK: Pictures

fn number(doc: &Document, d: &Dictionary, key: &[u8]) -> Option<i64> {
    d.get_deref(key, doc).ok()?.as_i64().ok()
}

/// How many colors each pixel is made of, for the plain color spaces.
fn channels(doc: &Document, d: &Dictionary) -> Option<usize> {
    let space = d.get_deref(b"ColorSpace", doc).ok()?;
    let name = |n: &[u8]| match n {
        b"DeviceGray" | b"CalGray" | b"G" => Some(1),
        b"DeviceRGB" | b"CalRGB" | b"RGB" => Some(3),
        _ => None,
    };
    if let Ok(n) = space.as_name() {
        return name(n);
    }
    let parts = space.as_array().ok()?;
    let kind = parts.first()?.as_name().ok()?;
    if kind == b"ICCBased" {
        let profile = doc.dereference(parts.get(1)?).ok()?.1.as_stream().ok()?;
        return match number(doc, &profile.dict, b"N")? {
            1 => Some(1),
            3 => Some(3),
            _ => None,
        };
    }
    name(kind)
}

/// The longest side of each page in points, and the pictures on it.
fn largest_page(doc: &Document) -> (f64, HashMap<ObjectId, f64>) {
    let (mut most, mut sides) = (0f64, HashMap::new());
    for page in doc.get_pages().into_values() {
        let mut at = Some(page);
        let (mut side, mut found) = (None, None);
        for _ in 0..32 {
            let Some(d) = at.and_then(|id| doc.get_dictionary(id).ok()) else { break };
            if side.is_none() {
                side = d.get_deref(b"MediaBox", doc).ok().and_then(|b| b.as_array().ok()).and_then(|b| {
                    let v: Vec<f64> = b.iter().filter_map(|x| doc.dereference(x).ok()?.1.as_float().ok()).map(f64::from).collect();
                    (v.len() == 4).then(|| (v[2] - v[0]).abs().max((v[3] - v[1]).abs()))
                });
            }
            if found.is_none() {
                found = d.get_deref(b"Resources", doc).and_then(Object::as_dict).ok();
            }
            at = d.get(b"Parent").and_then(Object::as_reference).ok();
        }
        let side = side.unwrap_or(792.0).max(1.0);
        most = most.max(side);
        let Some(shown) = found.and_then(|r| r.get_deref(b"XObject", doc).ok()?.as_dict().ok()) else { continue };
        for (_, x) in shown.iter() {
            if let Ok(id) = x.as_reference() {
                let known = sides.entry(id).or_insert(side);
                *known = known.max(side);
            }
        }
    }
    (most, sides)
}

fn pictures(doc: &mut Document, gentle: f64, deflate: Deflate) {
    let (most, sides) = largest_page(doc);
    let (dpi, quality) = (72.0 * (300.0f64 / 72.0).powf(gentle), (25.0 + 60.0 * gentle).round() as u8);
    // A mask belongs to its picture: how large that is shown counts for both.
    let mut masks: HashMap<ObjectId, f64> = HashMap::new();
    for (id, object) in &doc.objects {
        if let Object::Stream(s) = object {
            if let Ok(mask) = s.dict.get(b"SMask").and_then(Object::as_reference) {
                masks.insert(mask, *sides.get(id).unwrap_or(&most));
            }
        }
    }
    let ids: Vec<ObjectId> = doc.objects.keys().copied().collect();
    let made: Vec<_> = ids
        .par_iter()
        .filter_map(|id| {
            let Object::Stream(s) = &doc.objects[id] else { return None };
            let side = masks.get(id).or(sides.get(id)).unwrap_or(&most);
            Some((*id, picture(doc, s, side / 72.0 * dpi, quality, masks.contains_key(id).then_some(deflate))?))
        })
        .collect();
    for (id, s) in made {
        doc.objects.insert(id, Object::Stream(s));
    }
}

/// A picture with at most `longest` pixels on its longest side, or None when it can't be made smaller safely.
/// Shown smaller than the page, it gets more pixels per inch than asked for, never fewer.
fn picture(doc: &Document, s: &Stream, longest: f64, quality: u8, mask: Option<Deflate>) -> Option<Stream> {
    let d = &s.dict;
    if d.get(b"Subtype").and_then(Object::as_name).ok()? != b"Image" || d.has(b"Mask") || d.has(b"Decode") || d.has(b"Matte") || d.has(b"ImageMask") {
        return None;
    }
    if let Ok(mask) = d.get_deref(b"SMask", doc) {
        if mask.as_stream().ok()?.dict.has(b"Matte") {
            return None;
        }
    }
    let (w, h) = (u32::try_from(number(doc, d, b"Width")?).ok()?, u32::try_from(number(doc, d, b"Height")?).ok()?);
    if number(doc, d, b"BitsPerComponent")? != 8 || w == 0 || h == 0 || u64::from(w) * u64::from(h) > 100_000_000 {
        return None;
    }
    let n = channels(doc, d)?;
    let filters = names(s);
    let image = match filters.iter().map(Vec::as_slice).collect::<Vec<_>>()[..] {
        [b"DCTDecode"] if !d.has(b"DecodeParms") => {
            let decoder = image::codecs::jpeg::JpegDecoder::new(std::io::Cursor::new(&s.content)).ok()?;
            if decoder.dimensions() != (w, h) || decoder.original_color_type().channel_count() as usize != n {
                return None;
            }
            DynamicImage::from_decoder(decoder).ok()?
        }
        [] | [b"FlateDecode"] | [b"LZWDecode"] => {
            let mut raw = if filters.is_empty() { s.content.clone() } else { s.get_plain_content_with_limit(MOST).ok()? };
            let size = w as usize * h as usize * n;
            if raw.len() < size {
                return None;
            }
            raw.truncate(size);
            if n == 1 { image::GrayImage::from_raw(w, h, raw)?.into() } else { DynamicImage::from(image::RgbImage::from_raw(w, h, raw)?) }
        }
        _ => return None,
    };
    let scale = longest / f64::from(w.max(h));
    let (nw, nh) = if scale < 0.95 { (((f64::from(w) * scale).round() as u32).max(1), ((f64::from(h) * scale).round() as u32).max(1)) } else { (w, h) };
    let image = if (nw, nh) == (w, h) { image } else { image.resize_exact(nw, nh, imageops::FilterType::CatmullRom) };
    let pixels = if n == 1 { image.into_luma8().into_raw() } else { image.into_rgb8().into_raw() };
    // Edges of a mask would get a halo from JPEG.
    let (filter, data) = if let Some(deflate) = mask {
        ("FlateDecode", deflate(&pixels))
    } else {
        let mut data = vec![];
        let mut encoder = Encoder::new(&mut data, quality);
        encoder.set_optimized_huffman_tables(true);
        encoder.set_sampling_factor(if quality < 80 { SamplingFactor::F_2_2 } else { SamplingFactor::F_1_1 });
        encoder.encode(&pixels, u16::try_from(nw).ok()?, u16::try_from(nh).ok()?, if n == 1 { ColorType::Luma } else { ColorType::Rgb }).ok()?;
        ("DCTDecode", data)
    };
    if data.len() >= s.content.len() {
        return None;
    }
    let mut dict = d.clone();
    dict.remove(b"DecodeParms");
    dict.set("Filter", filter);
    dict.set("Width", i64::from(nw));
    dict.set("Height", i64::from(nh));
    Some(Stream::new(dict, data))
}
