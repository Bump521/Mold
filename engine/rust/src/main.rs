//! Helper for the formats macOS can't handle itself. Mold runs it as
//! `mold-rust <operation> <input> <output> [options]`; errors go to stderr.
mod pdf;

use calamine::{open_workbook_auto_from_rs, Data, Reader};
use serde_json::{json, Map, Number, Value};
use std::error::Error;
use std::fs::{self, File};
use std::io::{BufReader, BufWriter, Cursor, Read, Seek, SeekFrom, Write};

type Res<T> = Result<T, Box<dyn Error>>;

fn main() {
    let a: Vec<String> = std::env::args().skip(1).collect();
    let result = match a.iter().map(String::as_str).collect::<Vec<_>>()[..] {
        ["sheets", i, o] => sheets(i, o),
        ["zst", i, o] => zst(i, o),
        ["unzst", i, o] => unzst(i, o),
        ["woff2", i, o] => font(i, o, true),
        ["unwoff2", i, o] => font(i, o, false),
        ["wav", i, o] => wav(i, o),
        ["mp3", i, o, kbps] => mp3(i, o, kbps),
        ["jxl", i, o, w, h, c] => jxl(i, o, w, h, c),
        ["obj", i, o] => obj(i, o),
        ["pdf", i, o, level, gentle, effort] => pdf::shrink(i, o, level, gentle, effort),
        ["yaml", i, o] => yaml(i, o),
        ["cbor", i, o] => pack(i, o, false),
        ["msgpack", i, o] => pack(i, o, true),
        ["uncbor", i, o] => unpack(i, o, false),
        ["unmsgpack", i, o] => unpack(i, o, true),
        _ => Err("unknown operation".into()),
    };
    if let Err(e) = result {
        eprintln!("{e}");
        std::process::exit(1);
    }
}

fn save(path: &str, v: &Value) -> Res<()> {
    let mut w = BufWriter::new(File::create(path)?);
    serde_json::to_writer(&mut w, v)?;
    Ok(w.flush()?)
}

// XLS, XLSB and ODS: [{"name": ..., "rows": [[...]]}]
fn sheets(i: &str, o: &str) -> Res<()> {
    let mut book = open_workbook_auto_from_rs(Cursor::new(fs::read(i)?))?;
    let mut out = vec![];
    for name in book.sheet_names() {
        let range = book.worksheet_range(&name)?;
        let rows: Vec<Value> = range.rows().map(|r| Value::Array(r.iter().map(cell).collect())).collect();
        if !rows.is_empty() {
            out.push(json!({"name": name, "rows": rows}));
        }
    }
    save(o, &Value::Array(out))
}

fn cell(d: &Data) -> Value {
    match d {
        Data::Int(n) => json!(n),
        Data::Float(f) if f.fract() == 0.0 && f.abs() < 1e15 => json!(*f as i64),
        Data::Float(f) => json!(f),
        Data::Bool(b) => json!(b),
        Data::Empty => Value::Null,
        Data::DateTime(t) if t.is_datetime() => {
            let (y, mo, d, h, mi, s, _) = t.to_ymd_hms_milli();
            json!(if (h, mi, s) == (0, 0, 0) { format!("{y:04}-{mo:02}-{d:02}") } else { format!("{y:04}-{mo:02}-{d:02} {h:02}:{mi:02}:{s:02}") })
        }
        other => json!(other.to_string()),
    }
}

fn zst(i: &str, o: &str) -> Res<()> {
    let mut e = zstd::Encoder::new(File::create(o)?, 9)?;
    e.include_checksum(true)?;
    std::io::copy(&mut File::open(i)?, &mut e)?;
    e.finish()?;
    Ok(())
}

fn unzst(i: &str, o: &str) -> Res<()> {
    std::io::copy(&mut zstd::Decoder::new(File::open(i)?)?, &mut File::create(o)?)?;
    Ok(())
}

fn font(i: &str, o: &str, pack: bool) -> Res<()> {
    let data = fs::read(i)?;
    let out = if pack { woofwoof::compress(&data, "", 11, true) } else { woofwoof::decompress(&data) };
    Ok(fs::write(o, out.ok_or("damaged font")?)?)
}

// Decodes any audio Symphonia knows, handing over interleaved samples.
fn decode(path: &str, mut each: impl FnMut(&[f32], u32, usize, bool) -> Res<()>) -> Res<()> {
    use symphonia::core::{codecs::audio::AudioDecoderOptions, errors::Error as E, formats::{probe::Hint, TrackType}, io::MediaSourceStream};
    let stream = MediaSourceStream::new(Box::new(File::open(path)?), Default::default());
    let mut format = symphonia::default::get_probe().probe(&Hint::new(), stream, Default::default(), Default::default())?;
    let track = format.default_track(TrackType::Audio).ok_or("no sound in this file")?;
    let id = track.id;
    let params = track.codec_params.as_ref().and_then(|p| p.audio()).ok_or("unknown audio codec")?;
    let deep = params.bits_per_sample.is_some_and(|b| b > 16);
    let mut decoder = symphonia::default::get_codecs().make_audio_decoder(params, &AudioDecoderOptions::default())?;
    let (mut samples, mut any) = (vec![], false);
    while let Some(packet) = format.next_packet()? {
        if packet.track_id != id {
            continue;
        }
        match decoder.decode(&packet) {
            Ok(b) => {
                samples.resize(b.samples_interleaved(), 0f32);
                b.copy_to_slice_interleaved(&mut samples);
                let (rate, channels) = (b.spec().rate(), b.spec().channels().count());
                if channels > 0 && !samples.is_empty() {
                    any = true;
                    each(&samples, rate, channels, deep)?;
                }
            }
            Err(E::DecodeError(_)) => {} // skip a damaged packet
            Err(e) => return Err(e.into()),
        }
    }
    if any { Ok(()) } else { Err("no sound could be decoded".into()) }
}

fn wav(i: &str, o: &str) -> Res<()> {
    let mut out = BufWriter::new(File::create(o)?);
    out.write_all(&[0; 44])?;
    let (mut size, mut shape) = (0u64, None);
    let mut width = 2u16; // bytes per sample
    decode(i, |s, rate, ch, deep| {
        if *shape.get_or_insert((rate, ch)) != (rate, ch) {
            return Err("the sound format changes partway through".into());
        }
        if deep {
            width = 3;
        }
        for v in s {
            let v = v.clamp(-1.0, 1.0);
            if deep { out.write_all(&((v * 8388607.0).round() as i32).to_le_bytes()[..3])? } else { out.write_all(&((v * 32767.0).round() as i16).to_le_bytes())? }
        }
        size += s.len() as u64 * width as u64;
        Ok(())
    })?;
    let (rate, ch) = shape.ok_or("no sound")?;
    let size = u32::try_from(size).ok().filter(|s| *s < u32::MAX - 44).ok_or("too long for a WAV file")?;
    let block = ch as u16 * width;
    let mut h = Vec::with_capacity(44);
    h.extend(b"RIFF");
    h.extend((36 + size).to_le_bytes());
    h.extend(b"WAVEfmt \x10\0\0\0\x01\0");
    h.extend((ch as u16).to_le_bytes());
    h.extend(rate.to_le_bytes());
    h.extend((rate * block as u32).to_le_bytes());
    h.extend(block.to_le_bytes());
    h.extend((width * 8).to_le_bytes());
    h.extend(b"data");
    h.extend(size.to_le_bytes());
    out.seek(SeekFrom::Start(0))?;
    out.write_all(&h)?;
    Ok(out.flush()?)
}

fn mp3(i: &str, o: &str, kbps: &str) -> Res<()> {
    use mp3lame_encoder::{max_required_buffer_size, Bitrate, Builder, FlushGap, InterleavedPcm, MonoPcm, Quality};
    let brate = match kbps { "96" => Bitrate::Kbps96, "128" => Bitrate::Kbps128, "160" => Bitrate::Kbps160, "192" => Bitrate::Kbps192, "256" => Bitrate::Kbps256, _ => Bitrate::Kbps320 };
    let fail = |e: &dyn std::fmt::Debug| format!("MP3 encoder: {e:?}");
    let mut file = BufWriter::new(File::create(o)?);
    let (mut encoder, mut shape, mut buf, mut stereo) = (None, None, Vec::<u8>::new(), vec![]);
    decode(i, |s, rate, ch, _| {
        if *shape.get_or_insert((rate, ch)) != (rate, ch) {
            return Err("the sound format changes partway through".into());
        }
        if encoder.is_none() {
            let mut b = Builder::new().ok_or("MP3 encoder unavailable")?;
            b.set_num_channels(ch.min(2) as u8).map_err(|e| fail(&e))?;
            b.set_sample_rate(rate).map_err(|e| fail(&e))?;
            if rate > 48000 {
                b.set_output_sample_rate(std::num::NonZeroU32::new(48000)).map_err(|e| fail(&e))?;
            }
            b.set_brate(brate).map_err(|e| fail(&e))?;
            b.set_quality(Quality::Good).map_err(|e| fail(&e))?;
            b.set_to_write_vbr_tag(true).map_err(|e| fail(&e))?;
            encoder = Some(b.build().map_err(|e| fail(&e))?);
        }
        let enc = encoder.as_mut().unwrap();
        buf.clear();
        buf.reserve(max_required_buffer_size(s.len()));
        if ch == 1 {
            enc.encode_to_vec(MonoPcm(s), &mut buf).map_err(|e| fail(&e))?;
        } else {
            let pcm = if ch == 2 { s } else {
                // Surround: front pair plus a share of everything else.
                stereo.clear();
                for f in s.chunks_exact(ch) {
                    let rest = f[2..].iter().sum::<f32>() * 0.5;
                    stereo.extend([((f[0] + rest) * 0.6).clamp(-1.0, 1.0), ((f[1] + rest) * 0.6).clamp(-1.0, 1.0)]);
                }
                &stereo[..]
            };
            enc.encode_to_vec(InterleavedPcm(pcm), &mut buf).map_err(|e| fail(&e))?;
        }
        Ok(file.write_all(&buf)?)
    })?;
    buf.clear();
    buf.reserve(7200);
    let mut encoder = encoder.ok_or("no sound")?;
    // FlushGap pads the last frame; without the padding the end is cut off.
    encoder.flush_to_vec::<FlushGap>(&mut buf).map_err(|e| fail(&e))?;
    file.write_all(&buf)?;
    // LAME leaves an empty first frame for this tag, which tells players the
    // exact length so they can skip the padding.
    buf.clear();
    buf.reserve(encoder.lame_tag_size());
    if encoder.lame_tag_encode_to_vec(&mut buf).is_some() {
        file.seek(SeekFrom::Start(0))?;
        file.write_all(&buf)?;
    }
    Ok(file.flush()?)
}

// Lossless JPEG XL from raw 8-bit RGB or RGBA.
fn jxl(i: &str, o: &str, w: &str, h: &str, c: &str) -> Res<()> {
    use zune_core::{bit_depth::BitDepth, colorspace::ColorSpace, options::EncoderOptions};
    let data = fs::read(i)?;
    let color = if c == "4" { ColorSpace::RGBA } else { ColorSpace::RGB };
    let options = EncoderOptions::new(w.parse()?, h.parse()?, color, BitDepth::Eight);
    let mut out = vec![];
    zune_jpegxl::JxlSimpleEncoder::new(&data, options).encode(&mut out).map_err(|e| format!("{e:?}"))?;
    Ok(fs::write(o, out)?)
}

// GLB and glTF meshes, with every node's transform applied.
fn obj(i: &str, o: &str) -> Res<()> {
    let (doc, buffers, _) = gltf::import(i)?;
    let mut out = BufWriter::new(File::create(o)?);
    let (mut base, mut faces) = (1usize, 0usize);
    let mut stack: Vec<(gltf::Node, [[f32; 4]; 4])> = vec![];
    let one = [[1., 0., 0., 0.], [0., 1., 0., 0.], [0., 0., 1., 0.], [0., 0., 0., 1.]];
    if let Some(scene) = doc.default_scene().or_else(|| doc.scenes().next()) {
        stack.extend(scene.nodes().map(|n| (n, one)));
    }
    while let Some((node, parent)) = stack.pop() {
        let local = node.transform().matrix();
        let mut m = [[0f32; 4]; 4];
        for c in 0..4 { for r in 0..4 { m[c][r] = (0..4).map(|k| parent[k][r] * local[c][k]).sum(); } }
        stack.extend(node.children().map(|n| (n, m)));
        let Some(mesh) = node.mesh() else { continue };
        for p in mesh.primitives() {
            let reader = p.reader(|b| buffers.get(b.index()).map(|d| &d.0[..]));
            let Some(points) = reader.read_positions() else { continue };
            let points: Vec<_> = points.collect();
            let index: Vec<u32> = match reader.read_indices() { Some(i) => i.into_u32().collect(), None => (0..points.len() as u32).collect() };
            use gltf::mesh::Mode;
            let triangles: Vec<[u32; 3]> = match p.mode() {
                Mode::Triangles => index.chunks_exact(3).map(|t| [t[0], t[1], t[2]]).collect(),
                Mode::TriangleStrip => index.windows(3).enumerate().map(|(n, t)| if n % 2 == 0 { [t[0], t[1], t[2]] } else { [t[1], t[0], t[2]] }).collect(),
                Mode::TriangleFan => index.windows(2).skip(1).map(|t| [index[0], t[0], t[1]]).collect(),
                _ => continue,
            };
            writeln!(out, "g mesh{base}")?;
            for v in &points {
                let q: Vec<f32> = (0..3).map(|r| m[0][r] * v[0] + m[1][r] * v[1] + m[2][r] * v[2] + m[3][r]).collect();
                writeln!(out, "v {} {} {}", q[0], q[1], q[2])?;
            }
            for t in triangles.iter().filter(|t| t.iter().all(|x| (*x as usize) < points.len())) {
                writeln!(out, "f {} {} {}", t[0] as usize + base, t[1] as usize + base, t[2] as usize + base)?;
                faces += 1;
            }
            base += points.len();
        }
    }
    if faces == 0 { return Err("no 3D shapes".into()); }
    Ok(out.flush()?)
}

// Full YAML, including anchors, tags, merge keys and several documents.
fn yaml(i: &str, o: &str) -> Res<()> {
    use serde::Deserialize;
    let text = fs::read_to_string(i)?;
    let mut docs = vec![];
    for d in serde_yaml_ng::Deserializer::from_str(&text) {
        let mut v = serde_yaml_ng::Value::deserialize(d)?;
        v.apply_merge()?;
        docs.push(from_yaml(v)?);
    }
    save(o, &if docs.len() == 1 { docs.remove(0) } else { Value::Array(docs) })
}

fn from_yaml(v: serde_yaml_ng::Value) -> Res<Value> {
    use serde_yaml_ng::Value as Y;
    Ok(match v {
        Y::Null => Value::Null,
        Y::Bool(b) => json!(b),
        Y::Number(n) => match (n.as_i64(), n.as_u64(), n.as_f64()) {
            (Some(i), _, _) => json!(i),
            (_, Some(u), _) => json!(u),
            (_, _, f) => f.and_then(Number::from_f64).map_or(json!(n.to_string()), Value::Number),
        },
        Y::String(s) => json!(s),
        Y::Sequence(s) => Value::Array(s.into_iter().map(from_yaml).collect::<Res<_>>()?),
        Y::Mapping(m) => {
            let mut out = Map::new();
            for (k, v) in m {
                let k = match from_yaml(k)? { Value::String(s) => s, other => other.to_string() };
                out.insert(k, from_yaml(v)?);
            }
            Value::Object(out)
        }
        Y::Tagged(t) => from_yaml(t.value)?,
    })
}

fn pack(i: &str, o: &str, msgpack: bool) -> Res<()> {
    let v: Value = serde_json::from_reader(BufReader::new(File::open(i)?))?;
    let mut out = vec![];
    if msgpack { rmp_serde::encode::write(&mut out, &v)? } else { ciborium::into_writer(&v, &mut out)? }
    Ok(fs::write(o, out)?)
}

fn unpack(i: &str, o: &str, msgpack: bool) -> Res<()> {
    let mut data = vec![];
    File::open(i)?.read_to_end(&mut data)?;
    let v: ciborium::Value = if msgpack { rmp_serde::from_slice(&data)? } else { ciborium::from_reader(&data[..])? };
    save(o, &from_cbor(v))
}

fn from_cbor(v: ciborium::Value) -> Value {
    use ciborium::Value as C;
    match v {
        C::Integer(n) => {
            let n = i128::from(n);
            i64::try_from(n).map(|x| json!(x)).or_else(|_| u64::try_from(n).map(|x| json!(x))).unwrap_or_else(|_| json!(n.to_string()))
        }
        C::Bytes(b) => json!(b.iter().map(|x| format!("{x:02x}")).collect::<String>()),
        C::Float(f) => Number::from_f64(f).map_or(Value::Null, Value::Number),
        C::Text(s) => json!(s),
        C::Bool(b) => json!(b),
        C::Tag(_, v) => from_cbor(*v),
        C::Array(a) => Value::Array(a.into_iter().map(from_cbor).collect()),
        C::Map(m) => Value::Object(m.into_iter().map(|(k, v)| (match from_cbor(k) { Value::String(s) => s, o => o.to_string() }, from_cbor(v))).collect()),
        _ => Value::Null,
    }
}
