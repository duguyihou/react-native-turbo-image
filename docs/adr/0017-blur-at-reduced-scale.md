# 0017: A blur with no resize runs at reduced scale

Status: accepted

## Context

`blur` is a Gaussian sigma in pixels of the image, so without `resize` it
has to act on the original: the same bitmap in a thumbnail and in a full
screen view (RFC §4.5c). That made it the one request whose cost follows the
source, not the view. For a 12 MP photo the blur alone took about 90 ms on
an M-series host, and the result stayed in the memory cache at 48 MB. The
advice was to pair `blur` with `resize`, which most uses did not.

A blur leaves no detail finer than its sigma. The pixels it was computed
from, and the pixels it is stored in, are mostly redundant.

## Decision

The core shrinks the image before it blurs, and hands back the small bitmap
for the view to scale up.

- **How much.** By 8 for a sigma of 16 or more, by 4 from 8, by 2 from 4,
  and not at all below 4: the largest reduction that leaves at least 2
  pixels of sigma to blur with, which the three-box approximation needs
  (`blurDownscaleFor`). The sigma shrinks with the image, so 9 on a quarter
  size copy is 2.25.
- **How.** Each n × n block is averaged into one pixel in a single pass, and
  the result is rounded up so no edge is lost: ceil(width / n) × ceil(height / n).
- **When.** Only where the view scales the image to its own box: `contain`,
  `cover` and `stretch`. `center` and `scale-down` draw a bitmap at its own
  size, so a smaller one would show smaller, which is the bug 1.x had with
  Nuke's blur (#437). `allowDownscaling={false}` asks for the original's
  pixels and keeps them. A `resize` names the width, and an image that size
  is cheap to blur already.
- **Identity.** The reduction is part of the spec and of the processor key
  (`ti2;b=16;d=8`), so the same source under `cover` and under `center` are
  two variants, as their pixels are. The key's version went from `ti1` to
  `ti2`.
- **Rule 3 holds.** The reduction follows the radius and the resize mode,
  never the view's size, so every view of one request shares one bitmap.

## Consequences

- Measured on an M-series host, 12 MP (`tmp/blur-bench/`, 2026-11-30): the
  blur step falls from about 91 ms to 36 ms (÷2), 14 ms (÷4) and 8 ms (÷8).
  Of each, 7 to 13 ms is the pass that shrinks the image. The memory-cache
  entry is 4, 16 or 64 times smaller.
- The image is still decoded at full size, so the decode's time and its
  transient memory are unchanged. Having the decoder subsample instead would
  save both, and the shrinking pass. It is not done: the step that blurs
  would have to know how far the decoder had already reduced the image, and
  neither Coil's transformation nor Nuke's processor is told the source's
  size.
- `onSuccess` reports the small bitmap's size for these requests, as it does
  for any downscaled image.
- The picture changes slightly. Scaled back up and compared with the full
  size blur, a 12 MP test image differed by 0.07 to 0.44 levels of 255 on
  average and by at most 10. Shrunk to the same size, the two agree within
  10 levels away from the edges (`AReducedBlurIsTheFullBlurShrunk`).
- Within a sigma of an edge they can differ more. Both blurs repeat the
  border, but the small copy repeats a block's average where the full size
  blur repeats one row of pixels, so an image whose outermost rows are
  unlike their neighbours (a one-pixel frame line) keeps less of that line's
  colour along its edges. A frame of true border pixels around the small
  copy was tried and did not close the gap, because every pass after the
  first repeats an already blurred border.
- An aspect ratio can shift by a fraction of a pixel in a block (1001 × 667
  becomes 126 × 84), as with any downscaled decode.

More: `cpp/include/turboimage/Processing.h` (`blurDownscale`,
`reducedGaussianBlur`); `cpp/src/ImageRequest.cpp` (`resolveRequest`, where
the resize mode decides); `ABlurShrinksTheBitmapOnlyWhereTheViewScalesIt`
in `cpp/tests/PropertyTest.cpp`.
