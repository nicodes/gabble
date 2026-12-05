import splash from "nicodes/splash@905cfb8cfa44174aa8f4e9fab7866ad71fd8d4f3";
import os;

fn main() {
    let reader, err = splash::open_wav(embed_file("cue.wav"));
    guard err.ok() else { write_stderr(str(err, "\n")); exit(1); }
    let info = reader.info();
    print(info.frame_count, " frames at ", info.sample_rate, " Hz");
    print(info.channels, " channel(s), ", info.encoding);
}
