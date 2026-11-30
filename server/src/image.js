import { PNG } from "pngjs";

/**
 * Works out the image size for a screen, keeping the longest edge at or under maxEdge.
 */
export function fitSize(width, height, maxEdge) {
  const scale = Math.min(1, maxEdge / Math.max(width, height));
  return {
    width: Math.max(1, Math.round(width * scale)),
    height: Math.max(1, Math.round(height * scale)),
  };
}

/**
 * Shrinks an RGBA buffer by averaging the source pixels that fall inside each target pixel.
 * Alpha is forced to opaque because VNC servers leave it at zero.
 */
export function downscaleRgba(source, sourceWidth, sourceHeight, targetWidth, targetHeight) {
  const target = Buffer.alloc(targetWidth * targetHeight * 4);
  const xRatio = sourceWidth / targetWidth;
  const yRatio = sourceHeight / targetHeight;

  for (let ty = 0; ty < targetHeight; ty++) {
    const yStart = Math.floor(ty * yRatio);
    const yEnd = Math.max(yStart + 1, Math.floor((ty + 1) * yRatio));

    for (let tx = 0; tx < targetWidth; tx++) {
      const xStart = Math.floor(tx * xRatio);
      const xEnd = Math.max(xStart + 1, Math.floor((tx + 1) * xRatio));

      let red = 0;
      let green = 0;
      let blue = 0;
      let count = 0;
      for (let sy = yStart; sy < yEnd; sy++) {
        for (let sx = xStart; sx < xEnd; sx++) {
          const offset = (sy * sourceWidth + sx) * 4;
          red += source[offset];
          green += source[offset + 1];
          blue += source[offset + 2];
          count++;
        }
      }

      const targetOffset = (ty * targetWidth + tx) * 4;
      target[targetOffset] = Math.round(red / count);
      target[targetOffset + 1] = Math.round(green / count);
      target[targetOffset + 2] = Math.round(blue / count);
      target[targetOffset + 3] = 255;
    }
  }

  return target;
}

/**
 * Encodes 4-byte pixels as an RGB PNG; the fourth byte is ignored.
 * One fixed row filter ("up") is much faster than pngjs trying all five, at about the same size.
 */
export function encodePng(pixels, width, height) {
  return PNG.sync.write({ width, height, data: pixels }, { colorType: 2, inputHasAlpha: true, filterType: 2 });
}
