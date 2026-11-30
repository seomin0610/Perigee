# TidalHeadphoneEQ

Headphone correction from AutoEq measurements. Pick your headphone model once per output device; the curve switches on whenever that device connects.

- Model list: built from AutoEq's `results/INDEX.md` at build time (`models.py`, one measurement per model: oratory1990, then crinacle, then the rest) and linked into the dylib as `__TEXT,__autoeq`
- Curve: picking a model downloads only its `<name> ParametricEQ.txt` from raw.githubusercontent.com and keeps it in Application Support. Equalizer APO / squig.link ParametricEQ files can be imported too
- DSP: RBJ cookbook biquads (PK, LSC, HSC) + the file's preamp, as a stage on TidalCore's v1 audio tap, so it needs Secondary Login and doesn't touch HLS or downloaded songs. Runs after TidalKaraoke and before TidalLoudness, whose limiter catches any peaks
- Devices are told apart by `AVAudioSession` output UID; the port name is only shown, never used to guess the model

`cc -O2 dsp_test.c -lm && ./a.out` checks the parser and filter responses.

## Build

    ./build.sh [<decrypted TIDAL.ipa>]

## AutoEq

The model list and curves come from [AutoEq](https://github.com/jaakkopasanen/AutoEq):

MIT License

Copyright (c) 2018-2022 Jaakko Pasanen

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
