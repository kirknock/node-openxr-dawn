# @kirknock/node-openxr-dawn

A patched [Dawn](https://dawn.googlesource.com/dawn) `dawn.node` (Linux x64,
glibc) that renders WebGPU straight into OpenXR swapchain images, with no
copies. The Vulkan backend can create its instance and device through
`XR_KHR_vulkan_enable2`. It can also wrap OpenXR swapchain `VkImage`s as
WebGPU textures.

```bash
npm install @kirknock/node-openxr-dawn
```

```js
const dawn = require('@kirknock/node-openxr-dawn'); // { create, globals, xr }
```

## Requirements

- Linux x64 with glibc 2.38 or later (Ubuntu 24.04, Debian 13, Fedora 39 or newer)
- A Vulkan driver and loader (`libvulkan.so.1`), which are loaded at runtime
- Node.js 18 or later. The addon uses Node-API, so one binary works with every Node version.

## Dawn source

| | |
|---|---|
| Repository | https://dawn.googlesource.com/dawn |
| Branch | `main` (first in Chromium release branch `chromium/8144`) |
| Commit | [`0a17724d8378360d9c2235d87a5d6e19a6b6b262`](https://dawn.googlesource.com/dawn/+/0a17724d8378360d9c2235d87a5d6e19a6b6b262) (2026-11-04) |
| Patches | `third_party/dawn/patches/0001-openxr-swapchain-interop.patch`, `0002-tier1-storage-formats-without-feature.patch`, `0003-wgsl-step-as-select.patch` |

The commit is pinned in `third_party/dawn/COMMIT`; update this table when it changes.

### What the patches change

- **0001, OpenXR swapchain interop:** the Vulkan backend can create its instance
  and device through `XR_KHR_vulkan_enable2`, and wrap OpenXR swapchain
  `VkImage`s as WebGPU textures.
- **0002, the storage formats of `texture-formats-tier1` without the feature:**
  Dawn offers `texture-formats-tier1` only when the GPU supports every format
  it covers, including rendering and blending the snorm formats. Without the
  feature, none of its formats can be a storage texture, so `r8unorm` storage
  textures fail even on GPUs that support them. Mesa's lavapipe, for one,
  supports every format as a storage image but can't blend snorm formats.
  With this patch, the Vulkan backend accepts each of these formats as a
  read-only or write-only storage texture when the GPU reports
  `shaderStorageImageExtendedFormats` and `STORAGE_IMAGE` support for it.
  The device's features stay as Dawn reports them, so `texture-formats-tier1`
  is still missing on such GPUs. Dawn now accepts those textures, where a
  browser's WebGPU would report a validation error. Babylon.js's IBL shadows
  need this: they write their voxel grid to an `r8unorm` 3D storage texture
  without checking for the feature.
- **0003, `step()` as WGSL defines it:** WGSL's `step(edge, x)` is 1 if
  `edge <= x`, else 0, so a NaN `x` gives 0, as on D3D and Metal. Tint turned
  it into SPIR-V's GLSL `Step` ("0 if `x < edge`"), which gives 1 for NaN.
  Tint's SPIR-V builtin polyfill now lowers it to `select(0, 1, edge <= x)`,
  identical for every other value. Babylon.js's SSAO2 shader computes with NaN
  where nothing is drawn, and on Mesa's lavapipe the old `Step` turned the
  empty background black.

## Building

```bash
npm run build      # scripts/build-dawn-node.sh: toolchain, Dawn sources and build in out/
npm run smoke      # loads ./dawn.node and checks its exports
```

The script downloads pinned CMake and Go into `out/toolchain`, fetches Dawn at
the commit in `third_party/dawn/COMMIT`, applies `third_party/dawn/patches/`
and builds `dawn.node` into the package root. You need `git`, `python3`,
`curl`, `ninja` and a C++20 compiler (GCC 13 is tested). `DAWN_JOBS` sets the
build parallelism (default 4; one translation unit can take more than 1 GB).

`third_party/dawn/dawn-node.map` exports only the Node-API entry points. Node
exports its own Abseil, so if this addon exported Abseil too, Dawn would end
up running Node's copy.

## Releases

GitHub Actions builds every push and pull request (`.github/workflows/ci.yml`).
To publish a release, push a tag `v<version>` that matches `package.json`:

```bash
npm version patch          # bumps package.json, commits and tags
git push --follow-tags
```

`.github/workflows/release.yml` builds the binary and publishes it to npm
through trusted publishing (OIDC, with provenance). It also attaches the binary
to a GitHub Release.

## License

The patches and scripts are BSD-3-Clause (`LICENSE`). The published binary
contains Dawn, whose license ships as `LICENSE.dawn`, and the libraries Dawn
statically links.
