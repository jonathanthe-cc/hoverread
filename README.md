# HoverRead

A local-first macOS menu bar app: highlight text anywhere, hover over it, and **speak it**, **save it to notes**, or **ask Gemini** about it.

> Status: planning. See [PRD.md](PRD.md).

## Features (planned)
- Detects highlighted text under the pointer in any app (macOS Accessibility).
- Text-to-speech with [Phonon 40m multilingual](https://huggingface.co/gradium/phonon-40m-multilingual), fully on device (en, fr, de, es, pt).
- Smart filter: skips table pipes, markup and symbols; reads only words and numbers.
- Notes sidebar: a searchable brain-dump of passages you saved.
- Ask Gemini: the only network feature, using your own API key stored in the Keychain.

## Requirements
- macOS 15+ on Apple silicon (tested on M2, 8 GB).

## Getting the TTS model
The model is gated and **not** included in this repo.

1. Accept the terms at https://huggingface.co/gradium/phonon-40m-multilingual
2. Sign in: `uvx --from huggingface_hub hf auth login`
3. Download into the git-ignored `models/` folder:
   ```sh
   uvx --from huggingface_hub hf download gradium/phonon-40m-multilingual \
     --local-dir models/phonon-40m-multilingual
   ```
4. Quick test:
   ```sh
   uvx ptts --model ./models/phonon-40m-multilingual --lang en --quant q8 "Hello" -o hello.wav
   ```

## License
HoverRead's code is MIT licensed (see [LICENSE](LICENSE)).
The Phonon model weights are licensed **CC BY-NC 4.0** by Gradium (non-commercial use only) and are downloaded separately.
