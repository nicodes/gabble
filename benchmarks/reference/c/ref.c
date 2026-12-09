/* Development-only benchmark reference: decodes a whole file with dr_libs, minimp3 or stb_vorbis, N times, and
 * prints the same RESULT lines as benchmarks/bench.goose. Never shipped. Headers are fetched by benchmarks/run.py. */
#define DR_WAV_IMPLEMENTATION
#define DR_FLAC_IMPLEMENTATION
#define DR_MP3_IMPLEMENTATION
#include "dr_wav.h"
#include "dr_flac.h"
#include "dr_mp3.h"
#define MINIMP3_IMPLEMENTATION
#define MINIMP3_FLOAT_OUTPUT
#include "minimp3_ex.h"
int stbv_decode(const unsigned char *bytes, int size, int *channels, int *rate, short **pcm);
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <time.h>

static int64_t now_ns(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1000000000LL + t.tv_nsec; }

static int64_t checksum(const float *s, size_t n) {
    uint64_t h = 1469598103934665603ULL;
    for (size_t i = 0; i < n; i++) { int64_t q = (int64_t)((double)s[i] * 8388608.0); h = (h ^ (uint64_t)q) * 1099511628211ULL; }
    return (int64_t)h;
}

int main(int argc, char **argv) {
    if (argc < 4) return 2;
    const char *lib = argv[1], *path = argv[2];
    int iterations = atoi(argv[3]);
    FILE *f = fopen(path, "rb"); if (!f) return 1;
    fseek(f, 0, SEEK_END); long size = ftell(f); fseek(f, 0, SEEK_SET);
    unsigned char *bytes = malloc(size); if (fread(bytes, 1, size, f) != (size_t)size) return 1; fclose(f);
    for (int i = 0; i < iterations; i++) {
        int64_t start = now_ns(), frames = 0; unsigned rate = 0, channels = 0; float *out = NULL; size_t samples = 0;
        if (!strcmp(lib, "dr_wav")) {
            drwav_uint64 n; out = drwav_open_memory_and_read_pcm_frames_f32(bytes, size, &channels, &rate, &n, NULL); frames = n;
        } else if (!strcmp(lib, "dr_flac")) {
            drflac_uint64 n; out = drflac_open_memory_and_read_pcm_frames_f32(bytes, size, &channels, &rate, &n, NULL); frames = n;
        } else if (!strcmp(lib, "dr_mp3")) {
            drmp3_config c; drmp3_uint64 n; out = drmp3_open_memory_and_read_pcm_frames_f32(bytes, size, &c, &n, NULL); frames = n; channels = c.channels; rate = c.sampleRate;
        } else if (!strcmp(lib, "minimp3")) {
            mp3dec_t dec; mp3dec_file_info_t info; mp3dec_load_buf(&dec, bytes, size, &info, NULL, NULL);
            out = info.buffer; frames = info.samples / info.channels; channels = info.channels; rate = info.hz;
        } else if (!strcmp(lib, "stb_vorbis")) {
            int ch, hz; short *pcm; int n = stbv_decode(bytes, (int)size, &ch, &hz, &pcm);
            frames = n; channels = ch; rate = hz;
            out = malloc(sizeof(float) * (size_t)n * ch);
            for (long k = 0; k < (long)n * ch; k++) out[k] = pcm[k] / 32768.0f;
            free(pcm);
        }
        int64_t elapsed = now_ns() - start;
        if (!out) { fprintf(stderr, "decode failed\n"); return 1; }
        samples = (size_t)frames * channels;
        printf("RESULT ns=%lld frames=%lld rate=%u channels=%u bytes=%ld checksum=%lld\n", (long long)elapsed, (long long)frames, rate, channels, size, (long long)checksum(out, samples));
        free(out);
    }
    return 0;
}
