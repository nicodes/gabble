// Development-only benchmark reference: decodes a whole file with symphonia, N times, and prints the same RESULT
// lines as benchmarks/bench.goose. Never shipped.
use std::io::Cursor;
use std::time::Instant;
use symphonia::core::audio::SampleBuffer;
use symphonia::core::codecs::DecoderOptions;
use symphonia::core::errors::Error;
use symphonia::core::formats::FormatOptions;
use symphonia::core::io::MediaSourceStream;
use symphonia::core::meta::MetadataOptions;
use symphonia::core::probe::Hint;

fn checksum(samples: &[f32]) -> i64 {
    let mut hash: u64 = 1469598103934665603;
    for s in samples {
        let q = ((*s as f64) * 8388608.0) as i64;
        hash = (hash ^ (q as u64)).wrapping_mul(1099511628211);
    }
    hash as i64
}

fn decode(bytes: &[u8], extension: &str) -> (Vec<f32>, u32, usize) {
    let source = MediaSourceStream::new(Box::new(Cursor::new(bytes.to_vec())), Default::default());
    let mut hint = Hint::new();
    hint.with_extension(extension);
    let probed = symphonia::default::get_probe()
        .format(&hint, source, &FormatOptions::default(), &MetadataOptions::default())
        .expect("probe");
    let mut format = probed.format;
    let track = format.default_track().expect("track").clone();
    let mut decoder = symphonia::default::get_codecs()
        .make(&track.codec_params, &DecoderOptions::default())
        .expect("decoder");
    let mut out: Vec<f32> = Vec::new();
    let (mut rate, mut channels) = (0u32, 0usize);
    let mut buffer: Option<SampleBuffer<f32>> = None;
    loop {
        let packet = match format.next_packet() {
            Ok(p) => p,
            Err(Error::IoError(_)) | Err(Error::ResetRequired) => break,
            Err(e) => panic!("{e}"),
        };
        if packet.track_id() != track.id {
            continue;
        }
        match decoder.decode(&packet) {
            Ok(decoded) => {
                let spec = *decoded.spec();
                rate = spec.rate;
                channels = spec.channels.count();
                let b = buffer.get_or_insert_with(|| SampleBuffer::<f32>::new(decoded.capacity() as u64, spec));
                b.copy_interleaved_ref(decoded);
                out.extend_from_slice(b.samples());
            }
            Err(Error::DecodeError(_)) => continue,
            Err(e) => panic!("{e}"),
        }
    }
    (out, rate, channels)
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let path = &args[1];
    let iterations: usize = args[2].parse().unwrap();
    let bytes = std::fs::read(path).unwrap();
    let extension = path.rsplit('.').next().unwrap();
    for _ in 0..iterations {
        let start = Instant::now();
        let (samples, rate, channels) = decode(&bytes, extension);
        let ns = start.elapsed().as_nanos();
        println!(
            "RESULT ns={} frames={} rate={} channels={} bytes={} checksum={}",
            ns,
            samples.len() / channels.max(1),
            rate,
            channels,
            bytes.len(),
            checksum(&samples)
        );
    }
}
