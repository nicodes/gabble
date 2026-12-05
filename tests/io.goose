import splash from "..";
import os;

fn main() {
    let arguments = args();
    assert(arguments.len == 4);
    let input = arguments[1];
    let output = arguments[2];
    let missing = arguments[3];

    let clip, read_error = splash::load_wav(input);
    assert(read_error.ok() && clip.sample_rate == 44100 && clip.channels == 2 && clip.frames() == 2);
    let _, missing_error = splash::load_wav(missing);
    assert(missing_error.kind == splash::ErrorKind.FileRead);

    assert(write_file(output, "previous bytes"));
    let invalid_clip = splash::Clip {};
    let invalid = splash::save_wav(output, invalid_clip);
    assert(invalid.kind == splash::ErrorKind.InvalidClip);
    var previous: u8[>..] = [];
    assert(read_file(output, previous) && previous[..] == "previous bytes");

    assert(splash::save_wav(output, clip).ok());
    let reopened, reopen_error = splash::load_wav(output);
    assert(reopen_error.ok() && reopened.sample_rate == clip.sample_rate && reopened.channels == clip.channels);
    assert(reopened.samples[..] == clip.samples[..]);
    let bad_path = splash::save_wav(missing, clip);
    assert(bad_path.kind == splash::ErrorKind.FileWrite);
    print("WAV path checks passed");
}
