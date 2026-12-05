import splash from "nicodes/splash@v0.1.0";
import os;

fn main() {
    let reader, err = splash::open_audio(embed_file("cue.wav"));
    guard err.ok() else { write_stderr(str(err, "\n")); exit(1); }
    let info = reader.info();
    print(info.frame_count, " frames at ", info.sample_rate, " Hz");
    print(info.channels, " channel(s), ", info.format);
}
