"""Runs the real node.lua against a mocked info-beamer API and checks that the
matrix handed to gl.modelMultiply puts the picture corners where configured.

    uv run --with lupa python tests/test_node.py
"""
import json
import pathlib

import lupa

try:
    from lupa import luajit21 as lua_impl  # info-beamer runs LuaJIT
except ImportError:
    try:
        from lupa import lua51 as lua_impl
    except ImportError:
        lua_impl = lupa

NODE = (pathlib.Path(__file__).resolve().parent.parent / "node.lua").read_text()
W, H = 1920, 1080

MOCK = r"""
NATIVE_WIDTH, NATIVE_HEIGHT = ...
log = { mult = {}, draws = {}, disposed = 0, children = 0, loaded = {} }
local function obj(kind, name)
    local o = { kind = kind, name = name }
    function o:draw(x1, y1, x2, y2) log.draws[#log.draws + 1] = { kind, name, x1, y1, x2, y2 } end
    function o:dispose() log.disposed = log.disposed + 1 end
    function o:size() return NATIVE_WIDTH, NATIVE_HEIGHT end
    return o
end
gl = {
    setup = function() end, clear = function() end,
    pushMatrix = function() log.mult = {} end, popMatrix = function() end,
    modelMultiply = function(...) log.mult = { ... } end,
}
resource = {
    create_colored_texture = function() return obj("color") end,
    load_image = function(n) log.loaded[#log.loaded + 1] = n return obj("image", n) end,
    load_video = function(o) log.loaded[#log.loaded + 1] = o.file
        assert(o.raw == false, "video must not be raw") return obj("video", o.file) end,
    render_child = function(n) log.children = log.children + 1 return obj("child", n) end,
}
node = {}
watchers = {}
util = {
    no_globals = function() end,
    json_watch = function(name, fn) watchers[name] = fn end,
    draw_correct = function(o, ...) o:draw(...) end,
}
function set_config(c) watchers["config.json"](c) end
"""


def main():
    lua = lua_impl.LuaRuntime(unpack_returned_tuples=True)
    lua.execute(MOCK, W, H)
    lua.execute(NODE)
    g = lua.globals()

    def configure(**cfg):
        base = {"test_pattern": False, "background": {"r": 0, "g": 0, "b": 0, "a": 1},
                "content": {"asset_name": "empty.png", "type": "image"}, "audio": False}
        base.update(cfg)
        g.set_config(lua.execute("return " + to_lua(base)))

    def render():
        g.node.render()
        return list(g.log.mult.values()) if g.log.mult else None

    def project(m, x, y):
        # column-major 4x4, vertex (x, y, 0, 1)
        cx = m[0] * x + m[4] * y + m[12]
        cy = m[1] * x + m[5] * y + m[13]
        cw = m[3] * x + m[7] * y + m[15]
        assert cw > 0, "w must be positive"
        return cx / cw, cy / cw

    def check_quad(m, quad):
        src = [(0, 0), (W, 0), (W, H), (0, H)]
        for (sx, sy), (ex, ey) in zip(src, quad):
            px, py = project(m, sx, sy)
            assert abs(px - ex) < 1e-6 and abs(py - ey) < 1e-6, ((sx, sy), (px, py), (ex, ey))

    # 1. zero offsets -> identity mapping
    configure()
    check_quad(render(), [(0, 0), (W, 0), (W, H), (0, H)])

    # 2. classic keystone (top wider than bottom on screen -> pull top corners in)
    configure(tl_x=120, tl_y=40, tr_x=90, tr_y=25, br_x=10, br_y=30, bl_x=0, bl_y=15)
    check_quad(render(), [(120, 40), (W - 90, 25), (W - 10, H - 30), (0, H - 15)])

    # 3. pure parallelogram shift (affine branch)
    configure(tl_x=50, tl_y=0, tr_x=-50, tr_y=0, br_x=50, br_y=0, bl_x=-50, bl_y=0)
    check_quad(render(), [(50, 0), (W + 50, 0), (W - 50, H), (-50, H)])

    # 4. extreme but convex
    configure(tl_x=800, tl_y=300, tr_x=10, tr_y=0, br_x=10, br_y=0, bl_x=800, bl_y=300)
    good = render()
    check_quad(good, [(800, 300), (W - 10, 0), (W - 10, H), (800, H - 300)])

    # 5. bow-tie (crossed corners) is rejected and the last valid warp is kept
    configure(tl_x=W, tl_y=0, tr_x=W, tr_y=0, br_x=0, br_y=0, bl_x=0, bl_y=0)
    assert render() == good, "invalid corners must keep previous warp"

    # 6. child content: rendered each frame, previous surface disposed
    configure(content={"asset_name": "mychild", "type": "child"})
    before = g.log.disposed
    for _ in range(3):
        render()
    assert g.log.children == 3
    assert g.log.disposed - before == 2, "previous child surface disposed each frame"

    # 7. video content loads once (non-raw), survives corner-only changes
    configure(content={"asset_name": "clip.mp4", "type": "video"})
    configure(content={"asset_name": "clip.mp4", "type": "video"}, tl_x=5)
    assert list(g.log.loaded.values()).count("clip.mp4") == 1
    g.log.draws = lua.table()
    render()
    assert any(d[1] == "video" for d in g.log.draws.values())

    # 8. test pattern replaces content
    configure(content={"asset_name": "clip.mp4", "type": "video"}, test_pattern=True)
    g.log.draws = lua.table()
    render()
    assert not any(d[1] == "video" for d in g.log.draws.values())

    print("all tests passed")


def to_lua(v):
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, (int, float)):
        return repr(v)
    if isinstance(v, str):
        return json.dumps(v)
    if isinstance(v, dict):
        return "{" + ",".join(f"[{json.dumps(k)}]={to_lua(x)}" for k, x in v.items()) + "}"
    raise TypeError(v)


if __name__ == "__main__":
    main()
