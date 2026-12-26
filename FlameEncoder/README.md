# FlameEncoder

Chapterize's MP3 encoder: [FLAME](https://github.com/marcoarment/flame), Marco
Arment's podcast-tuned modifications of LAME (the encoder in Forecast), plus a
small Swift layer.

- `Sources/CFlame` is FLAME's `lame/libmp3lame`, `lame/include/lame.h` and
  `lame/mpglib/mpglib.h`, copied from upstream commit `7f495df` (2026-12-20),
  based on LAME 4.1 beta 1. The sources are not modified. `config.h` and
  `libmp3lame/vcsrevision.h` are what upstream's `configure` and `make`
  generate on an arm64 Mac (`--disable-decoder`), with one edit: NEON is
  enabled by the compiler's target instead of unconditionally, so the same
  header serves an x86_64 simulator slice. Upstream's Intel SIMD files
  (`vector/xmm_*`, `vector/avx*`) are left out; Intel builds use the C paths.
- `Sources/FlameEncoder` reads a PCM file with `AVAudioFile` and writes CBR MP3.

## License

LAME and the FLAME modifications are under the GNU Library General Public
License, version 2 or later (`Sources/CFlame/COPYING`). Chapterize links the
library statically; the complete source of the library as shipped is this
folder, and Chapterize itself is open source, which is what lets anyone relink
it. The About tab in Mac Settings carries the acknowledgement.

## Updating

1. Clone upstream and run `sh configure --disable-shared --enable-static
   --disable-decoder && make` in `lame/`.
2. Replace `Sources/CFlame/libmp3lame` (the `.c` and `.h` files, plus
   `vector/neon_choose_table.c` and the `vector/*.h` headers), `include/lame.h`
   and `mpglib/mpglib.h`. Copy the generated `config.h` and
   `libmp3lame/vcsrevision.h`, then reapply the NEON guard in `config.h`.
3. Run `swift test` here and update the commit above.

Two things the Swift layer has to get right, both of which fail silently:
FLAME's 48-frame lookahead makes the first encode calls return zero bytes, and
the final flush needs `LAME_FLAME_FLUSH_BUFFER_SIZE` bytes, not stock LAME's
7200. The tests cover both.
