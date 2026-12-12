-- Keystone / corner-pin wrapper for info-beamer hosted.
--
-- Renders a child package (or an image/video) into the full native-resolution
-- canvas, then draws it through a projective transform so the four corners of
-- the picture land exactly where you configure them. Everything outside the
-- warped quad is painted with the background color (black by default), so a
-- projector that overshoots a physical frame can be pulled in to fit it.

gl.setup(NATIVE_WIDTH, NATIVE_HEIGHT)

util.no_globals()

local W, H = NATIVE_WIDTH, NATIVE_HEIGHT

-------------------------------------------------------------------------------
-- Homography math
-------------------------------------------------------------------------------

-- Returns the 3x3 matrix (row-major: m11..m33) that maps the source rectangle
-- (0,0)-(sw,sh) onto the quad q = {x0,y0, x1,y1, x2,y2, x3,y3} given in the
-- order top-left, top-right, bottom-right, bottom-left.
-- Square-to-quad solution after Heckbert, "Fundamentals of Texture Mapping".
local function rect_to_quad(sw, sh, q)
    local x0, y0, x1, y1, x2, y2, x3, y3 = unpack(q)

    -- Reject self-intersecting or concave quads: all edge cross products must
    -- share a sign, otherwise the projective mapping folds over itself.
    local function cross(ax, ay, bx, by, cx, cy)
        return (bx - ax) * (cy - by) - (by - ay) * (cx - bx)
    end
    local c0 = cross(x3, y3, x0, y0, x1, y1)
    local c1 = cross(x0, y0, x1, y1, x2, y2)
    local c2 = cross(x1, y1, x2, y2, x3, y3)
    local c3 = cross(x2, y2, x3, y3, x0, y0)
    if not ((c0 > 0 and c1 > 0 and c2 > 0 and c3 > 0) or
            (c0 < 0 and c1 < 0 and c2 < 0 and c3 < 0)) then
        return nil, "corners do not form a convex quad"
    end

    local dx1, dy1 = x1 - x2, y1 - y2
    local dx2, dy2 = x3 - x2, y3 - y2
    local dx3, dy3 = x0 - x1 + x2 - x3, y0 - y1 + y2 - y3

    local a, b, c, d, e, f, g, h
    if dx3 == 0 and dy3 == 0 then
        -- parallelogram: plain affine transform
        a, b, c = x1 - x0, x3 - x0, x0
        d, e, f = y1 - y0, y3 - y0, y0
        g, h = 0, 0
    else
        local den = dx1 * dy2 - dx2 * dy1
        if den == 0 then
            return nil, "degenerate quad"
        end
        g = (dx3 * dy2 - dx2 * dy3) / den
        h = (dx1 * dy3 - dx3 * dy1) / den
        a, b, c = x1 - x0 + g * x1, x3 - x0 + h * x3, x0
        d, e, f = y1 - y0 + g * y1, y3 - y0 + h * y3, y0
    end

    -- The homogeneous w must stay positive across the whole source rect, or
    -- vertices end up behind the projection and get clipped. w is linear in
    -- (u,v), so checking the four corners covers the whole rect.
    for _, uv in ipairs{{0, 0}, {1, 0}, {1, 1}, {0, 1}} do
        if g * uv[1] + h * uv[2] + 1 <= 0 then
            return nil, "quad is too extreme to map"
        end
    end

    -- fold the source-rect scaling (u = X/sw, v = Y/sh) into the matrix
    return {
        a / sw, b / sh, c,
        d / sw, e / sh, f,
        g / sw, h / sh, 1,
    }
end

-- Multiplies the current modelview matrix with a 2D projective 3x3 matrix.
-- gl.modelMultiply takes a 4x4 matrix in OpenGL column-major order, the same
-- layout info-beamer's own matrix2d.apply_gl uses.
local function apply_homography(m)
    gl.modelMultiply(
        m[1], m[4], 0, m[7],
        m[2], m[5], 0, m[8],
        0,    0,    1, 0,
        m[3], m[6], 0, m[9]
    )
end

-------------------------------------------------------------------------------
-- State driven by config.json
-------------------------------------------------------------------------------

local warp          -- 3x3 matrix or nil (nil = draw unwarped)
local warp_error    -- string shown on screen when the corners are invalid
local bg = {0, 0, 0, 1}
local test_pattern = true
local content = { kind = "none" }
local child_surface -- last render_child() result, disposed on the next frame

local function dispose_content()
    if content.obj then
        content.obj:dispose()
    end
    content = { kind = "none" }
end

local function load_content(res, audio)
    if not res or not res.asset_name then
        dispose_content()
        return
    end
    -- unchanged? keep the current object (avoids restarting videos on every
    -- unrelated config change such as moving a corner)
    if content.asset_name == res.asset_name and content.kind == res.type
       and content.audio == audio then
        return
    end
    dispose_content()
    if res.type == "child" then
        content = { kind = "child", asset_name = res.asset_name }
    elseif res.type == "video" then
        content = {
            kind = "video", asset_name = res.asset_name, audio = audio,
            -- never raw: raw videos bypass GL and can't be warped
            obj = resource.load_video{
                file = res.asset_name, looped = true, audio = audio, raw = false,
            },
        }
    elseif res.type == "image" and res.asset_name ~= "empty.png" then
        content = {
            kind = "image", asset_name = res.asset_name,
            obj = resource.load_image(res.asset_name),
        }
    end
end

local function corner(config, name)
    return tonumber(config[name]) or 0
end

util.json_watch("config.json", function(config)
    -- corner offsets are in native pixels, positive values pull the corner
    -- towards the inside of the picture
    local quad = {
        0 + corner(config, "tl_x"), 0 + corner(config, "tl_y"),
        W - corner(config, "tr_x"), 0 + corner(config, "tr_y"),
        W - corner(config, "br_x"), H - corner(config, "br_y"),
        0 + corner(config, "bl_x"), H - corner(config, "bl_y"),
    }
    local m, err = rect_to_quad(W, H, quad)
    if m then
        warp, warp_error = m, nil
    else
        -- keep showing the last valid warp rather than snapping to full
        -- screen, which would overshoot the frame again
        warp_error = err
        print("keystone: ignoring corners: " .. err)
    end

    if config.background then
        local c = config.background
        bg = { c.r or c[1] or 0, c.g or c[2] or 0, c.b or c[3] or 0, 1 }
    end
    test_pattern = config.test_pattern and true or false
    load_content(config.content, config.audio and true or false)
end)

-------------------------------------------------------------------------------
-- Drawing
-------------------------------------------------------------------------------

local white = resource.create_colored_texture(1, 1, 1, 1)
local grey  = resource.create_colored_texture(0.18, 0.18, 0.18, 1)
local red   = resource.create_colored_texture(1, 0.15, 0.15, 1)
local green = resource.create_colored_texture(0.15, 1, 0.15, 1)
local blue  = resource.create_colored_texture(0.2, 0.4, 1, 1)
local yellow = resource.create_colored_texture(1, 0.9, 0.1, 1)

-- Alignment pattern drawn in source coordinates, so it gets warped exactly
-- like real content: thick outer border, 16x9 grid, center cross, and color
-- coded corners (TL red, TR green, BR blue, BL yellow).
local function draw_test_pattern()
    grey:draw(0, 0, W, H)
    local t = math.max(2, math.floor(W / 640))
    for i = 1, 15 do
        local x = math.floor(W * i / 16)
        white:draw(x - t / 2, 0, x + t / 2, H, 0.5)
    end
    for i = 1, 8 do
        local y = math.floor(H * i / 9)
        white:draw(0, y - t / 2, W, y + t / 2, 0.5)
    end
    local b = t * 4
    white:draw(0, 0, W, b)
    white:draw(0, H - b, W, H)
    white:draw(0, 0, b, H)
    white:draw(W - b, 0, W, H)
    local cx, cy, cl = W / 2, H / 2, H / 6
    white:draw(cx - b / 2, cy - cl, cx + b / 2, cy + cl)
    white:draw(cx - cl, cy - b / 2, cx + cl, cy + b / 2)
    local s = math.floor(H / 10)
    red:draw(0, 0, s, s)
    green:draw(W - s, 0, W, s)
    blue:draw(W - s, H - s, W, H)
    yellow:draw(0, H - s, s, H)
end

local function draw_content()
    if content.kind == "child" then
        if child_surface then
            child_surface:dispose()
            child_surface = nil
        end
        local ok, surface = pcall(resource.render_child, content.asset_name)
        if ok and surface then
            child_surface = surface
            surface:draw(0, 0, W, H)
        end
    elseif content.kind == "image" then
        util.draw_correct(content.obj, 0, 0, W, H)
    elseif content.kind == "video" then
        util.draw_correct(content.obj, 0, 0, W, H)
    end
end

function node.render()
    gl.clear(bg[1], bg[2], bg[3], bg[4])

    gl.pushMatrix()
    if warp then
        apply_homography(warp)
    end
    if test_pattern then
        draw_test_pattern()
    else
        draw_content()
    end
    gl.popMatrix()

    if warp_error and test_pattern then
        -- red bar along the top: the configured corners are invalid and the
        -- previous valid warp is still in use
        red:draw(0, 0, W, math.max(8, H / 60))
    end
end
