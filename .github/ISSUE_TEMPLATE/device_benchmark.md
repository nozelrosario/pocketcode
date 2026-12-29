---
name: Device benchmark
about: Share llm-server bench results from your Android phone
title: "[bench] "
labels: benchmark
---

## Device Details
- **Phone / SoC:** (e.g., Snapdragon / Dimensity / Exynos)
- **GPU:** (e.g., Adreno / Mali)
- **RAM:**
- **Android version:**
- **Vulkan version (from `llm-server devices`):**

## Benchmark Summary
Run `llm-server bench` and paste the summary table (and winning flags):

```text
Model:
Mode: quick / deep
CPU:     pp=... t/s | tg=... t/s
Vulkan:  pp=... t/s | tg=... t/s | flags: ...
OpenCL:  pp=... t/s | tg=... t/s (or unavailable)
```

## Notes / Quirks
Any driver crashes, watchdog resets (`ErrorDeviceLost`), thermal throttling, or helpful `--vk-disable-*` flags.
