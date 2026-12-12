# Keystone Corner Pin

[![Import](https://cdn.infobeamer.com/s/img/import.png)](https://info-beamer.com/use?url=https://github.com/media-arts-collective/package-keystone.git)

An info-beamer hosted package that corner-pins whatever it displays. Use it
when a projector's image overshoots a physical frame or screen. You move each
of the four corners inward until the picture sits exactly inside the frame.
Everything outside the warped picture is drawn black, so the projector lights
nothing past the frame.

The warp is a true perspective (homography) transform, not a trapezoid
squeeze. Straight lines stay straight and the content isn't distorted unevenly.

## Setup

1. Add this package to info-beamer hosted: the Import button above, or the git
   URL `https://github.com/media-arts-collective/package-keystone.git`. Then create a setup from it and assign the
   projector's device to it.
2. Pick the **Content**:
   - **An image or video**: choose it directly in the Content selector.
   - **Another package** (a playlist, a dashboard, …): add that package as a
     child of this one on the package page. It then appears as a choice in
     the Content selector.
3. Leave **Show test pattern** on. The projector shows a grid, a thick white
   border and color-coded corners:
   - top left: red
   - top right: green
   - bottom right: blue
   - bottom left: yellow
4. Adjust the eight corner values until the white border sits just inside
   your frame, then save. Values are in native display pixels, measured
   inward from each corner of the full projector image:
   - X pulls a corner horizontally toward the middle.
   - Y pulls it vertically toward the middle.
   - Negative values push it outward.
5. Turn off the test pattern.

If the corners would cross over or fold the picture, the device ignores them
and keeps the last valid shape. While the test pattern is on, a red bar
appears along the top edge to show this.

## Limitations

- **Raw video can't be warped.** On the Pi, "raw" video is composited by the
  hardware video layer, outside of OpenGL. Many stock video players use raw
  video. If you nest such a player as a child, its videos won't follow the
  keystone. To get warped video, pick the video directly as this package's
  Content: the package always loads its own video as non-raw.
- **A child package costs a full-screen copy every frame.** That copy is what
  `resource.render_child` makes. Expect a lower frame rate than running the
  child on its own, most of all at 4K or on older Pis.
- The warp covers one flat surface (4 corners). It doesn't correct curved
  screens or lens distortion.

## Development

`tests/test_node.py` runs the real `node.lua` against a mocked info-beamer
API. It checks that the matrix passed to `gl.modelMultiply` maps the
picture's corners onto the configured points, and that invalid corners are
rejected. It also covers the content handling.

```
uv run --with lupa python tests/test_node.py
```
