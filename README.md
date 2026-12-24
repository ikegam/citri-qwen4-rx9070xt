# Citri for Qwen4 on RX 9070 XT

This is a [Citri](https://github.com/kazuho/citri) engine for Qwen4-35B-A3B on a single **Radeon RX 9070 XT (RDNA4, 16 GB)**. It is [Kazuho Oku's RX 7900 XTX engine](https://github.com/kazuho/citri-qwen4-rx7900xtx) with what a 16 GB RDNA4 card needs. The model's full **262,144-token context**, the DFlash2 drafter and image input all fit in the card's memory.

Measured on one RX 9070 XT with the default model (ISTA-DASLab's GSQ-RCO IQ3_XXS), DFlash2 on, 262,144-token context:

| | Result |
| --- | ---: |
| Decode, six agent prompts of 6K–18K tokens, sampled | 208–258 tokens/s (median 232) |
| Prefill, 244,762-token prompt, three planted facts recalled | about 3,800 tokens/s (64 s) |
| The same prompt with a changed last line | 1 s (244,224 tokens reused) |
| Image, 1024×640 invoice read (Q2_K_XL model) | 2.0–3.3 s |
| VRAM in use, of 16,304 MiB | 15,912 MiB |

[How these were measured, and the other configurations tried](#measurements)

## Credits

- **Kazuho Oku** wrote the engine. This repository is a fork that follows his `main`: the `main` branch here is a fast-forward mirror of it.
- **gdexkarma** found the RDNA4 cooperative-matrix layout and wrote the fix, the 4-bit attention cache and the matrix-core threshold for routed experts, in [gdexkarma/citron](https://github.com/gdexkarma/citron). Those commits are cherry-picked here with their authorship. The 262,144-token window on a 16 GB card comes from that 4-bit cache: the fork fits it too with `--kv-cache q4`. This engine makes it the default and measures it.
- This repository adds the port of those changes to the Citri engine layout, the defaults for a 16 GB card, a cap on reasoning tokens, and the measurements below.

Upstream's README, which documents the options and features this engine inherits, is kept as [UPSTREAM-README.md](UPSTREAM-README.md).

**Related engine.** [gdexkarma/citri-qwen4heretic-rx9070xt](https://github.com/gdexkarma/citri-qwen4heretic-rx9070xt) (`Qwen4Heretic/RX9070XT`) builds on this one: Heretic (abliterated) weights applied at load, token bans, and a 229,376-token default context that leaves room for a desktop on the same card.

## Install

There is no RubyGems release yet. Build from a checkout. It needs Ruby 3.2 or later with its development headers, Rake, Git, CMake, GNU Make, C and C++ compilers with OpenMP, Vulkan headers and loader, `glslc` from shaderc 2025.2 or later, SPIR-V Tools and `unzip`. Git LFS is needed for the LangFix weights.

```sh
gem install citri
git clone https://github.com/ikegam/citri-qwen4-rx9070xt.git
cd citri-qwen4-rx9070xt
git submodule update --init
rake
citri -I lib --engine Qwen4/RX9070XT --listen
```

The first start downloads the model (15.5 GB), its n-gram table (21.8 GB), the drafter and the vision projector into the Hugging Face cache, as upstream does. `citri` then serves the OpenAI-compatible endpoint at `http://127.0.0.1:8080/v1` and the chat UI at `http://127.0.0.1:8080/`.

Do not install this engine and `citri-qwen4-rx7900xtx` side by side: they share file names.

`rake test` passes with the `citri` 0.1.5 core.

## What differs from the RX 7900 XTX engine

| | RX 7900 XTX engine | This engine |
| --- | --- | --- |
| Cooperative-matrix layout | RDNA3 | RDNA4, chosen from the device name (`CITRI_WMMA=gfx11` or `gfx12` overrides) |
| Attention cache | Q8 | 4-bit (`--kv-cache q4`); `q8` and `k8v4` remain selectable |
| Prompt batch | 4,096 rows | 2,048 rows (`CITRI_PREFILL_BATCH`) |
| Routed IQ experts on matrix cores | from 4,096 rows | from 1,024 rows (`CITRI_WIDE_WMMA_BATCH`) |
| Sparse page of the K/V ranges | 4 KiB | 64 KiB, which RADV asks for (Mesa 26.3.1) |
| Reasoning cap | none | `--reasoning-budget N`, or `reasoning_budget_tokens` in a request |

**Why the layout matters.** RDNA4 lays out 16×16 cooperative-matrix fragments differently from RDNA3. With the RDNA3 layout on an RDNA4 card nothing fails: short prompts answer correctly, and prompts of 64 tokens or more come back as fluent text about something else. Check a port with a long prompt whose answer you can verify.

**Why the cache is 4-bit.** With the Q8 cache, a 16 GB card holds about 128K tokens of context alongside the weights. With 4-bit K and V the whole 262,144-token window fits together with the drafter. `k8v4` at 262,144 does not fit: the driver places the overflow in system memory without an error and decode falls to about 44 tokens/s. If decode is suddenly several times slower, check that the card's memory has not overflowed (`mem_info_gtt_used` in sysfs was 0.4 GiB in every configuration that fit).

**Images on 16 GB.** Upstream encodes images on the GPU since 0.1.4. With the full window this card has no room left for the encoder, so for each image the session's K/V moves to host memory and back. The 1024×640 invoice takes 2.0–3.3 s (5.6 s with the CPU encoder before), and an image sent in the middle of an 89K-token conversation was answered in 2.2 s with the conversation intact. `GGML_VK_VISIBLE_DEVICES` must not hide the card, or image requests are refused.

**The reasoning cap.** When a request's reasoning reaches the budget, the engine closes the thought and continues from the cached prefix to the answer. Without it, Qwen4 at the default effort often reasons for several thousand tokens on prompts that need a short decision.

## Measurements

One RX 9070 XT (16 GB) on OCuLink (PCIe 4.0 ×4), Ryzen 7 255, 64 GB RAM, Linux 7.3.6, Mesa 26.3.1 (RADV). The power limit of the card was 231 W.

The six agent prompts are real prompts of an agent that reads market tables and answers in a fixed format (three of about 17K tokens, three of 6K–7K), sent with sampling and a reasoning budget. "Quality" is twelve questions with machine-checkable answers and three coding tasks run against tests, asked twice. The long prompt has three facts planted at its start, middle and end.

| Model | Drafter | Context | VRAM (MiB) | Decode (tokens/s) | Quality | Long prompt |
| --- | --- | ---: | ---: | ---: | --- | --- |
| ISTA GSQ-RCO IQ3_XXS (default) | DFlash2 | 262,144 | 15,912 | 208–258 | 24/24, 6/6 | 244,762 tokens: 3/3 in 64 s |
| ISTA GSQ-RCO IQ3_XXS | DFlash2 | 196,608 | 15,512 | 207–262 | — | — |
| GSQ-RCO Q2_K_XL (a community requantization), after merging upstream 0.1.4 | DFlash2 | 262,144 | 15,792 | 202–309 | 24/24, 6/6 | 244,762 tokens: 3/3 in 66 s |

Earlier measurements on gdexkarma's fork, before the port to the Citri layout, with a GSQ-RCO Q2_K_XL model:

| Setting | Decode (tokens/s, median) | Note |
| --- | ---: | --- |
| No drafter | 162 | |
| DFlash2, width 8, confidence 0.35 / 0.5 / 0.7 | 220 / 229 / 220 | the cutoff makes no measurable difference |
| DFlash2, width 4 | 231 | |
| Prompt batch 512 → 2,048 with routed experts on matrix cores | — | prefill of the six prompts 21.4 s → 19.6 s, 200 MiB less VRAM |
| `--kv-cache k8v4` at 262,144 | 44 | overflows the card |

Without a drafter, one decode step takes about 6 ms, and more than half of it is the dense projection kernel reading weights. Decode on this card is close to what its memory bandwidth allows; the drafter is where the remaining speed comes from.

## Branches

- `main` is a fast-forward mirror of [kazuho/citri-qwen4-rx7900xtx](https://github.com/kazuho/citri-qwen4-rx7900xtx) `main` (GitHub's "Sync fork" keeps it current). Nothing else is committed to it.
- `rx9070xt` (the default branch) is `main` plus this engine's changes. Upstream is merged into it.

To keep those merges small, the engine's parts stay under upstream's paths (`lib/citri/engine/qwen4/rx7900xtx/`). `lib/citri/engine/qwen4/rx9070xt.rb` holds what is specific to this card.

## Contributing

Issues and pull requests are welcome from everyone, including benchmark results from your own card.

Open pull requests against the `rx9070xt` branch of `ikegam/citri-qwen4-rx9070xt`. This repository is a fork, so GitHub may preselect `kazuho/citri-qwen4-rx7900xtx` as the base: please check it before you submit. `main` only mirrors upstream and takes no changes here. Changes that are not specific to this card are better sent upstream.

## License

MIT, as upstream. See [LICENSE](LICENSE).
