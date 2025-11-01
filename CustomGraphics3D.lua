-- CustomGraphics3D.lua
-- Simple toggleable 3D viewport rendered in a custom window using the draw API
-- Hotkey: Numpad * to toggle visibility
-- Controls: WASD = move, Q/E = down/up, Arrow keys = look, Shift = fast, Ctrl = slow
-- Displays camera position (x,y,z) and angles (pitch,yaw)

-- Notes:
-- - This is a self-contained software 3D renderer that projects simple 3D lines to 2D.
-- - It does NOT rely on the game camera; all math is done locally.
-- - Keycodes follow Windows VK codes where possible.

local VK = {
    MOUSE_LEFT   = 1,
    MOUSE_RIGHT  = 2,
    SHIFT        = 0x10, -- 16
    CTRL         = 0x11, -- 17
    Q            = 0x51, -- 81
    E            = 0x45, -- 69
    W            = 0x57, -- 87
    A            = 0x41, -- 65
    S            = 0x53, -- 83
    D            = 0x44, -- 68
    UP           = 0x26, -- 38
    DOWN         = 0x28, -- 40
    LEFT         = 0x25, -- 37
    RIGHT        = 0x27, -- 39
    NUM_MULTIPLY = 0x6A, -- 106 Numpad *
}

-- Toggle state
local visible = true

-- UI / Window
local font = draw.CreateFont("Bahnschrift", 16, 400, true)
local font_small = draw.CreateFont("Bahnschrift", 12, 300, true)

-- Window placement and size
local viewport = {
    x = 80,
    y = 80,
    w = 640,
    h = 400
}

-- Dragging state
local dragging = false
local drag_off_x, drag_off_y = 0, 0

-- Resizing state
local resizing = false
local resize_start = nil -- {mx,my, win_x,win_y,win_w,win_h, left,right,top,bottom}
local RESIZE_MARGIN = 6
local MIN_W, MIN_H = 320, 200

-- Mouse look state
local rmb_looking = false
local last_mx, last_my = nil, nil
local look_sensitivity = 0.2 -- deg per pixel


-- Camera state
local cam = {
    pos = { x = 0.0, y = 1.8, z = -5.0 }, -- start slightly above ground looking toward +Z
    pitch = 0.0, -- x axis rotation (degrees)
    yaw = 0.0,   -- y axis rotation (degrees)
    fov = 75.0,  -- field of view (degrees)
    near = 0.05,
    far  = 1000.0
}

-- Math helpers
local function deg2rad(a)
    return a * math.pi / 180.0
end

local function clamp(x, a, b)
    if x < a then return a end
    if x > b then return b end
    return x
end

local function vec3_add(a, b)
    return { x = a.x + b.x, y = a.y + b.y, z = a.z + b.z }
end

local function vec3_sub(a, b)
    return { x = a.x - b.x, y = a.y - b.y, z = a.z - b.z }
end

local function vec3_scale(a, s)
    return { x = a.x * s, y = a.y * s, z = a.z * s }
end

local function vec3_dot(a, b)
    return a.x*b.x + a.y*b.y + a.z*b.z
end

local function vec3_length(a)
    return math.sqrt(vec3_dot(a, a))
end

local function vec3_norm(a)
    local l = vec3_length(a)
    if l == 0 then return {x=0,y=0,z=0} end
    return { x = a.x/l, y = a.y/l, z = a.z/l }
end

local function vec3_cross(a, b)
    return { x = a.y*b.z - a.z*b.y, y = a.z*b.x - a.x*b.z, z = a.x*b.y - a.y*b.x }
end

-- Compute camera basis vectors from yaw/pitch (right-handed)
local function camera_basis(pitch, yaw)
    local cp, sp = math.cos(deg2rad(pitch)), math.sin(deg2rad(pitch))
    local cy, sy = math.cos(deg2rad(yaw)),   math.sin(deg2rad(yaw))

    -- Forward (Z-forward)
    local forward = { x =  cy*cp, y = -sp, z = sy*cp }
    -- Right is +X in camera space
    local right   = { x = -sy,   y = 0.0, z = cy }
    -- Up is orthogonal
    local up      = { x =  cy*sp, y = cp, z = sy*sp }
    return forward, right, up
end

-- Transform world point into camera space
local function world_to_view(p, camPos, pitch, yaw)
    local forward, right, up = camera_basis(pitch, yaw)
    -- Translate
    local d = vec3_sub(p, camPos)
    -- View space coordinates are dot with basis
    return {
        x = vec3_dot(d, right),
        y = vec3_dot(d, up),
        z = vec3_dot(d, forward)
    }
end

-- Perspective project view-space point to screen inside viewport
local function project_point(view, vp, fov_deg, near, far)
    if view.z <= near then return nil end -- behind near plane or camera

    local aspect = vp.w / vp.h
    local f = 1.0 / math.tan(deg2rad(fov_deg) / 2.0)

    local px = (view.x * f / aspect) / view.z
    local py = (view.y * f) / view.z

    -- NDC -> viewport
    local sx = vp.x + (px * 0.5 + 0.5) * vp.w
    local sy = vp.y + (-py * 0.5 + 0.5) * vp.h
    return sx, sy
end

local function draw_rect(x1, y1, x2, y2, r,g,b,a)
    draw.Color(r,g,b,a)
    draw.FilledRect(x1, y1, x2, y2)
end

local function draw_outline(x1, y1, x2, y2, r,g,b,a)
    draw.Color(r,g,b,a)
    draw.Line(x1, y1, x2, y1)
    draw.Line(x2, y1, x2, y2)
    draw.Line(x2, y2, x1, y2)
    draw.Line(x1, y2, x1, y1)
end

local function draw_text(x, y, text, r,g,b,a, font_override)
    draw.SetFont(font_override or font)
    draw.Color(r,g,b,a)
    draw.Text(x, y, text)
end

-- Scene geometry: a simple ground grid and some primitives/mesh utilities
local function generate_grid(size, step)
    local lines = {}
    for i = -size, size, step do
        table.insert(lines, { {x=i, y=0, z=-size}, {x=i, y=0, z=size} })
        table.insert(lines, { {x=-size, y=0, z=i}, {x=size, y=0, z=i} })
    end
    return lines
end

-- Scene scale factor to keep world compact inside viewport
local scene_scale = 0.7

-- Performance config
local MAX_DRAW_DISTANCE = 60.0 -- cull far triangles


local grid_lines = generate_grid(12, 1) -- smaller grid for performance

local function cube_lines(cx, cy, cz, s)
    cx, cy, cz, s = cx*scene_scale, cy*scene_scale, cz*scene_scale, s*scene_scale
    local hs = s/2
    local pts = {
        {x=cx-hs,y=cy-hs,z=cz-hs}, {x=cx+hs,y=cy-hs,z=cz-hs}, {x=cx+hs,y=cy+hs,z=cz-hs}, {x=cx-hs,y=cy+hs,z=cz-hs},
        {x=cx-hs,y=cy-hs,z=cz+hs}, {x=cx+hs,y=cy-hs,z=cz+hs}, {x=cx+hs,y=cy+hs,z=cz+hs}, {x=cx-hs,y=cy+hs,z=cz+hs},
    }
    local idx = {
        {1,2},{2,3},{3,4},{4,1}, -- back face
        {5,6},{6,7},{7,8},{8,5}, -- front face
        {1,5},{2,6},{3,7},{4,8}, -- connect
    }
    local lines = {}
    for _, e in ipairs(idx) do
        local a,b = pts[e[1]], pts[e[2]]
        table.insert(lines, {a,b})
    end
    return lines
end

local test_cubes = {
    cube_lines( 0, 0.5,  5, 1.0),
    cube_lines( 3, 1.0, 10, 2.0),
    cube_lines(-4, 0.5,  8, 1.0),
}

-- Triangle mesh utilities for solid colored faces
local function make_vec(x,y,z) return {x=x,y=y,z=z} end

local function project_vertex(p)
    local v = world_to_view(p, cam.pos, cam.pitch, cam.yaw)
    if v.z <= cam.near then return nil end
    local sx, sy = project_point(v, viewport, cam.fov, cam.near, cam.far)
    if not sx then return nil end
    return {x=sx, y=sy, z=v.z}
end

-- Lighting config
local lighting = {
    sun_dir = vec3_norm({x = 0.6, y = -0.7, z = 0.4}), -- directional light
    sun_col = {255, 244, 220},
    ambient = {r = 60, g = 60, b = 70},
    shadow_strength = 0.5,
}

-- Simple Lambert lighting for a face (opaque by default)
local function lambert_color(base, n)
    local L = lighting.sun_dir
    local ndotl = math.max(0, n.x*L.x + n.y*L.y + n.z*L.z)
    local amb = lighting.ambient
    local alpha = 255 -- force opaque unless explicitly set lower
    local r = math.min(255, amb.r + base[1] * (0.35 + 0.65 * ndotl))
    local g = math.min(255, amb.g + base[2] * (0.35 + 0.65 * ndotl))
    local b = math.min(255, amb.b + base[3] * (0.35 + 0.65 * ndotl))
    if base[4] ~= nil then alpha = base[4] end
    return r, g, b, alpha
end

-- Projected triangle with shading
local function draw_mesh(triangles)
    -- prepare projected triangles with average depth
    local projected = {}
    for i, tri in ipairs(triangles) do
        local p0w, p1w, p2w = tri[1], tri[2], tri[3]
        -- Distance culling
        local to_cam0 = vec3_sub(p0w, cam.pos)
        local to_cam1 = vec3_sub(p1w, cam.pos)
        local to_cam2 = vec3_sub(p2w, cam.pos)
        local d2 = math.min(vec3_dot(to_cam0,to_cam0), math.min(vec3_dot(to_cam1,to_cam1), vec3_dot(to_cam2,to_cam2)))
        if d2 <= MAX_DRAW_DISTANCE*MAX_DRAW_DISTANCE then
            -- Compute face normal in world space
            local e1 = vec3_sub(p1w, p0w)
            local e2 = vec3_sub(p2w, p0w)
            local n = vec3_norm(vec3_cross(e1, e2))
            -- Backface culling
            local to_cam = vec3_sub(cam.pos, p0w)
            if vec3_dot(n, to_cam) > 0 then
                local p0 = project_vertex(p0w)
                local p1 = project_vertex(p1w)
                local p2 = project_vertex(p2w)
                if p0 and p1 and p2 then
                    local avgz = (p0.z + p1.z + p2.z) / 3
                    table.insert(projected, {p0, p1, p2, color=tri.color, depth=avgz, normal=n})
                end
            end
        end
    end
    table.sort(projected, function(a,b) return a.depth > b.depth end) -- far to near
    for _, t in ipairs(projected) do
        local r,g,b,a = lambert_color(t.color, t.normal)
        draw.Color(r,g,b,a)
        draw.Triangle(t[1].x, t[1].y, t[2].x, t[2].y, t[3].x, t[3].y)
    end
end

local function add_quad(tris, p1,p2,p3,p4, color)
    table.insert(tris, {p1,p2,p3, color=color})
    table.insert(tris, {p1,p3,p4, color=color})
end

local function make_house(cx, cy, cz)
    local sx = scene_scale
    local w = 6*sx
    local d = 8*sx
    local h = 3*sx
    local roof_h = 2*sx
    local eps = 0.01

    local x1, x2 = cx - w/2, cx + w/2
    local z1, z2 = cz - d/2, cz + d/2
    local y0, y1 = cy, cy + h
    local y2 = y1 + roof_h

    local tris = {}
    -- Colors
    -- Materials (solid walls, optional translucency only for windows)
    local wall_col = {200, 190, 180, 255}
    local roof_col = {160, 40, 40, 255}
    local window_col = {120, 170, 220, 200}
    local door_col = {110, 70, 40, 255}

    -- Walls (quads)
    -- Front (facing +z2)
    add_quad(tris, make_vec(x1,y0,z2), make_vec(x2,y0,z2), make_vec(x2,y1,z2), make_vec(x1,y1,z2), wall_col)
    -- Back
    add_quad(tris, make_vec(x2,y0,z1), make_vec(x1,y0,z1), make_vec(x1,y1,z1), make_vec(x2,y1,z1), wall_col)
    -- Left
    add_quad(tris, make_vec(x1,y0,z1), make_vec(x1,y0,z2), make_vec(x1,y1,z2), make_vec(x1,y1,z1), wall_col)
    -- Right
    add_quad(tris, make_vec(x2,y0,z2), make_vec(x2,y0,z1), make_vec(x2,y1,z1), make_vec(x2,y1,z2), wall_col)

    -- Roof: simple gable along X axis: ridge from x1..x2 at center z
    local zr = (z1+z2)/2
    -- Left slope (towards z1 eave)
    add_quad(tris, make_vec(x1,y2,zr), make_vec(x2,y2,zr), make_vec(x2,y1,z1), make_vec(x1,y1,z1), roof_col)
    -- Right slope (towards z2 eave)
    add_quad(tris, make_vec(x2,y2,zr), make_vec(x1,y2,zr), make_vec(x1,y1,z2), make_vec(x2,y1,z2), roof_col)
    -- Front/back gable triangles to close wall tops
    table.insert(tris, { make_vec(cx, y2, z2), make_vec(x2, y1, z2), make_vec(x1, y1, z2), color=wall_col })
    table.insert(tris, { make_vec(cx, y2, z1), make_vec(x1, y1, z1), make_vec(x2, y1, z1), color=wall_col })

    -- Door on front
    local door_w = 1.2*sx
    local door_h = 2.2*sx
    local door_x1 = cx - door_w/2
    local door_x2 = cx + door_w/2
    local door_y1 = y0
    local door_y2 = y0 + door_h
    add_quad(tris, make_vec(door_x1,door_y1,z2+eps), make_vec(door_x2,door_y1,z2+eps), make_vec(door_x2,door_y2,z2+eps), make_vec(door_x1,door_y2,z2+eps), door_col)

    -- Windows (two front, one each side)
    local win_w = 1.0*sx
    local win_h = 1.0*sx
    local win_yc = y0 + 1.6*sx
    local win_y1 = win_yc - win_h/2
    local win_y2 = win_yc + win_h/2
    local win_dx = 1.8*sx

    -- Front left window
    add_quad(tris, make_vec(cx - win_dx - win_w/2, win_y1, z2+eps), make_vec(cx - win_dx + win_w/2, win_y1, z2+eps), make_vec(cx - win_dx + win_w/2, win_y2, z2+eps), make_vec(cx - win_dx - win_w/2, win_y2, z2+eps), window_col)
    -- Front right window
    add_quad(tris, make_vec(cx + win_dx - win_w/2, win_y1, z2+eps), make_vec(cx + win_dx + win_w/2, win_y1, z2+eps), make_vec(cx + win_dx + win_w/2, win_y2, z2+eps), make_vec(cx + win_dx - win_w/2, win_y2, z2+eps), window_col)

    -- Left wall window
    local lwx = x1 - eps
    add_quad(tris, make_vec(lwx, win_y1, cz - 1.2*sx), make_vec(lwx, win_y1, cz - 0.2*sx), make_vec(lwx, win_y2, cz - 0.2*sx), make_vec(lwx, win_y2, cz - 1.2*sx), window_col)

    -- Right wall window
    local rwx = x2 + eps
    add_quad(tris, make_vec(rwx, win_y1, cz + 0.2*sx), make_vec(rwx, win_y1, cz + 1.2*sx), make_vec(rwx, win_y2, cz + 1.2*sx), make_vec(rwx, win_y2, cz + 0.2*sx), window_col)

    return tris
end

local house_tris = make_house(0, 0, 12)

-- Additional environment: skyscrapers, trees, sun, sky gradient, and ground materials
local function make_cylinder(cx, cy, cz, radius, height, segments, color)
    local tris = {}
    segments = math.max(6, math.floor(segments or 12))
    for i=0,segments-1 do
        local a0 = (i / segments) * 2*math.pi
        local a1 = ((i+1) / segments) * 2*math.pi
        local x0, z0 = cx + math.cos(a0)*radius, cz + math.sin(a0)*radius
        local x1, z1 = cx + math.cos(a1)*radius, cz + math.sin(a1)*radius
        local y0, y1 = cy, cy + height
        -- side quad
        add_quad(tris, make_vec(x0,y0,z0), make_vec(x1,y0,z1), make_vec(x1,y1,z1), make_vec(x0,y1,z0), color)
    end
    return tris
end

local function make_cone(cx, cy, cz, radius, height, segments, color)
    local tris = {}
    segments = math.max(6, math.floor(segments or 12))
    local tip = make_vec(cx, cy + height, cz)
    for i=0,segments-1 do
        local a0 = (i / segments) * 2*math.pi
        local a1 = ((i+1) / segments) * 2*math.pi
        local x0, z0 = cx + math.cos(a0)*radius, cz + math.sin(a0)*radius
        local x1, z1 = cx + math.cos(a1)*radius, cz + math.sin(a1)*radius
        table.insert(tris, { make_vec(x0,cy,z0), make_vec(x1,cy,z1), tip, color=color })
    end
    return tris
end

local function make_tree(cx, cz)
    local sx = scene_scale
    local trunk = make_cylinder(cx, 0, cz, 0.2*sx, 2.0*sx, 10, {110,80,50,255})
    local leaves = make_cone(cx, 2.0*sx, cz, 1.0*sx, 2.0*sx, 12, {60,160,60,240})
    local tris = {}
    for _, t in ipairs(trunk) do table.insert(tris, t) end
    for _, t in ipairs(leaves) do table.insert(tris, t) end
    return tris
end

local function make_sun()
    return {
        position = {x = -20*scene_scale, y = 15*scene_scale, z = 5*scene_scale},
        color = {255, 240, 180, 255},
        radius = 1.5*scene_scale
    }
end

-- Procedural skyscraper generator: extruded boxes with window grid pattern
local function make_skyscraper(cx, cz, base_w, base_d, floors, floor_h, color_base, color_window)
    local tris = {}
    local y0 = 0
    local y1 = floors * floor_h
    local x1, x2 = cx - base_w/2, cx + base_w/2
    local z1, z2 = cz - base_d/2, cz + base_d/2
    local wall_col = color_base or {180,180,190,255}
    local win_col  = color_window or {100,140,200,230}

    -- Four walls
    add_quad(tris, make_vec(x1,y0,z2), make_vec(x2,y0,z2), make_vec(x2,y1,z2), make_vec(x1,y1,z2), wall_col) -- front
    add_quad(tris, make_vec(x2,y0,z1), make_vec(x1,y0,z1), make_vec(x1,y1,z1), make_vec(x2,y1,z1), wall_col) -- back
    add_quad(tris, make_vec(x1,y0,z1), make_vec(x1,y0,z2), make_vec(x1,y1,z2), make_vec(x1,y1,z1), wall_col) -- left
    add_quad(tris, make_vec(x2,y0,z2), make_vec(x2,y0,z1), make_vec(x2,y1,z1), make_vec(x2,y1,z2), wall_col) -- right

    -- Roof
    add_quad(tris, make_vec(x1,y1,z1), make_vec(x2,y1,z1), make_vec(x2,y1,z2), make_vec(x1,y1,z2), {170,170,170,255})

    -- Window pattern (thin quads slightly offset to avoid z-fight)
    local eps = 0.01
    local cols = math.max(3, math.floor(base_w / (1.0*scene_scale)))
    local rows = math.max(6, math.floor(floors * floor_h / (1.0*scene_scale)))
    local function add_wall_windows(xa, za, xb, zb, nx, nz)
        for ci=0,cols-1 do
            for ri=0,rows-1 do
                local wx1 = xa + (xb - xa) * (ci/cols) + 0.1*scene_scale * (nx)
                local wx2 = xa + (xb - xa) * ((ci+0.8)/cols) + 0.1*scene_scale * (nx)
                local wy1 = y0 + (ri/rows) * (y1 - y0) + 0.2*scene_scale
                local wy2 = y0 + ((ri+0.6)/rows) * (y1 - y0)
                local wz1 = za + (zb - za) * (ci/cols) + 0.1*scene_scale * (nz)
                local wz2 = za + (zb - za) * ((ci+0.8)/cols) + 0.1*scene_scale * (nz)
                add_quad(tris, make_vec(wx1,wy1,wz1), make_vec(wx2,wy1,wz2), make_vec(wx2,wy2,wz2), make_vec(wx1,wy2,wz1), win_col)
            end
        end
    end
    -- front and back (offset along their outward normals)
    add_wall_windows(x1, z2+eps, x2, z2+eps, 0, 1)
    add_wall_windows(x2, z1-eps, x1, z1-eps, 0,-1)
    -- left and right
    add_wall_windows(x1-eps, z1, x1-eps, z2, -1, 0)
    add_wall_windows(x2+eps, z2, x2+eps, z1,  1, 0)

    return tris
end

local world = {
    buildings = {
        make_skyscraper(-10*scene_scale, 22*scene_scale, 4*scene_scale, 4*scene_scale, 15, 0.8*scene_scale, {170,170,200,255}, {110,150,210,220}),
        make_skyscraper(  0*scene_scale, 26*scene_scale, 5*scene_scale, 3*scene_scale, 20, 0.7*scene_scale, {160,160,190,255}, {120,160,220,220}),
        make_skyscraper( 10*scene_scale, 22*scene_scale, 3*scene_scale, 4*scene_scale, 18, 0.75*scene_scale, {180,180,210,255}, {130,170,230,220}),
    },
    trees = {
        make_tree(-6*scene_scale, 10*scene_scale),
        make_tree(6*scene_scale, 10*scene_scale),
        make_tree(0*scene_scale, 20*scene_scale),
    },
    sun = make_sun(),
}

-- Handle input and camera movement
local function handle_input(dt)
    -- Toggle visibility on Numpad *
    if input.IsButtonPressed(VK.NUM_MULTIPLY) then
        visible = not visible
    end

    -- Zoom via mouse wheel: adjust FOV (Unity-style zoom)
    do
        local delta = input.GetMouseWheelDelta() or 0
        if delta ~= 0 then
            cam.fov = cam.fov - delta * 2.0 -- scroll up to zoom in
            cam.fov = clamp(cam.fov, 30.0, 100.0)
        end
    end

    if not visible then return end

    local speed = 4.0
    if input.IsButtonDown(VK.SHIFT) then speed = speed * 3.0 end
    if input.IsButtonDown(VK.CTRL)  then speed = speed * 0.25 end

    local forward, right, up = camera_basis(cam.pitch, cam.yaw)

    local move = {x=0,y=0,z=0}
    if input.IsButtonDown(VK.W) then move = vec3_add(move, forward) end
    if input.IsButtonDown(VK.S) then move = vec3_sub(move, forward) end
    if input.IsButtonDown(VK.D) then move = vec3_add(move, right) end
    if input.IsButtonDown(VK.A) then move = vec3_sub(move, right) end
    if input.IsButtonDown(VK.E) then move = vec3_add(move, {x=0,y=1,z=0}) end
    if input.IsButtonDown(VK.Q) then move = vec3_sub(move, {x=0,y=1,z=0}) end

    if move.x ~= 0 or move.y ~= 0 or move.z ~= 0 then
        move = vec3_norm(move)
        cam.pos = vec3_add(cam.pos, vec3_scale(move, speed * dt))
    end

    -- Mouse-look when holding RMB
    do
        local mx, my = input.GetMousePos()
        if input.IsButtonPressed(VK.MOUSE_RIGHT) then
            rmb_looking = true
            last_mx, last_my = mx, my
        elseif input.IsButtonReleased(VK.MOUSE_RIGHT) then
            rmb_looking = false
            last_mx, last_my = nil, nil
        end
        if rmb_looking and last_mx and last_my then
            local dx = mx - last_mx
            local dy = my - last_my
            cam.yaw = cam.yaw + dx * look_sensitivity
            cam.pitch = cam.pitch - dy * look_sensitivity
            last_mx, last_my = mx, my
        end
    end

    -- Look with arrow keys (alternative)
    local look_speed = 90.0 -- deg/sec
    if input.IsButtonDown(VK.LEFT)  then cam.yaw   = cam.yaw   - look_speed * dt end
    if input.IsButtonDown(VK.RIGHT) then cam.yaw   = cam.yaw   + look_speed * dt end
    if input.IsButtonDown(VK.UP)    then cam.pitch = cam.pitch - look_speed * dt end
    if input.IsButtonDown(VK.DOWN)  then cam.pitch = cam.pitch + look_speed * dt end

    cam.pitch = clamp(cam.pitch, -89.0, 89.0)
end

-- Draw the 3D viewport and UI
local function draw_viewport()
    -- Background window
    draw_rect(viewport.x-2, viewport.y-24, viewport.x+viewport.w+2, viewport.y+viewport.h+2, 0,0,0,200)
    draw_rect(viewport.x-1, viewport.y-23, viewport.x+viewport.w+1, viewport.y+viewport.h+1, 30,30,30,255)
    draw_rect(viewport.x, viewport.y-22, viewport.x+viewport.w, viewport.y-2, 45,45,45,255) -- title bar area
    draw_rect(viewport.x, viewport.y, viewport.x+viewport.w, viewport.y+viewport.h, 10,10,10,255) -- canvas
    draw_outline(viewport.x, viewport.y-22, viewport.x+viewport.w, viewport.y+viewport.h, 0,0,0,220)

    -- Title
    draw_text(viewport.x+8, viewport.y-18, "Custom 3D Viewport (Numpad * to toggle)", 255,255,255,255)

    -- Set scissor to keep rendering inside canvas
    draw.SetScissorRect(viewport.x, viewport.y, viewport.w, viewport.h)

    -- Render axes indicator in the corner
    local function draw_axes()
        local origin = {x=0,y=0,z=0}
        local axis_len = 1.5 * scene_scale
        local axes = {
            {vec3_add(origin, {x=axis_len,y=0,z=0}), 255,60,60},   -- X red
            {vec3_add(origin, {x=0,y=axis_len,z=0}), 60,255,60},   -- Y green
            {vec3_add(origin, {x=0,y=0,z=axis_len}), 60,160,255},  -- Z blue
        }
        for i, ax in ipairs(axes) do
            local v0 = world_to_view(origin, cam.pos, cam.pitch, cam.yaw)
            local v1 = world_to_view(ax[1],  cam.pos, cam.pitch, cam.yaw)
            local x0,y0 = project_point(v0, viewport, cam.fov, cam.near, cam.far)
            local x1,y1 = project_point(v1, viewport, cam.fov, cam.near, cam.far)
            if x0 and x1 then
                draw.Color(ax[2], ax[3], ax[4], 255)
                draw.Line(x0, y0, x1, y1)
            end
        end
    end

    -- Sky gradient
    do
        local sky_top = {120, 180, 255, 255}
        local sky_bot = {180, 220, 255, 255}
        -- Approximate vertical gradient by bands
        local bands = 20
        for i=0,bands-1 do
            local t1 = i / bands
            local t2 = (i+1) / bands
            local r = sky_top[1] + (sky_bot[1]-sky_top[1]) * t1
            local g = sky_top[2] + (sky_bot[2]-sky_top[2]) * t1
            local b = sky_top[3] + (sky_bot[3]-sky_top[3]) * t1
            draw.Color(r,g,b,255)
            local y1 = viewport.y + t1 * viewport.h
            local y2 = viewport.y + t2 * viewport.h
            draw.FilledRect(viewport.x, y1, viewport.x+viewport.w, y2)
        end
    end

    -- Ground plane with checker texture (grass/stone)
    do
        local grid_size = 40
        local tile = 2.0*scene_scale
        for gx=-grid_size,grid_size-1 do
            for gz=-grid_size,grid_size-1 do
                local is_stone = ((gx + gz) % 8) < 2 -- periodic stone patches
                local col = is_stone and {130,130,130,255} or {90,160,90,255}
                local p1 = {x = gx*tile,     y = 0, z = gz*tile}
                local p2 = {x = (gx+1)*tile, y = 0, z = gz*tile}
                local p3 = {x = (gx+1)*tile, y = 0, z = (gz+1)*tile}
                local p4 = {x = gx*tile,     y = 0, z = (gz+1)*tile}
                local v1 = project_vertex(p1)
                local v2 = project_vertex(p2)
                local v3 = project_vertex(p3)
                local v4 = project_vertex(p4)
                if v1 and v2 and v3 and v4 then
                    draw.Color(col[1],col[2],col[3],col[4])
                    draw.Triangle(v1.x,v1.y, v2.x,v2.y, v3.x,v3.y)
                    draw.Triangle(v1.x,v1.y, v3.x,v3.y, v4.x,v4.y)
                end
            end
        end
    end

    -- Stone path from camera forward
    do
        local path_col = {140, 140, 140, 255}
        local tiles = 10
        local tile_w = 1.0*scene_scale
        local tile_h = 1.5*scene_scale
        local dir, right = camera_basis(0, cam.yaw) -- ground-aligned forward based on yaw
        for i=0,tiles-1 do
            local t0 = i * tile_h
            local center = { x = 0 + t0*dir.x, y = 0, z = 6 + t0*dir.z }
            local p1 = vec3_add(center, {x= -tile_w*right.x, y=0, z= -tile_w*right.z})
            local p2 = vec3_add(center, {x=  tile_w*right.x, y=0, z=  tile_w*right.z})
            local p3 = vec3_add(p2,       {x= dir.x*tile_h,  y=0, z=  dir.z*tile_h})
            local p4 = vec3_add(p1,       {x= dir.x*tile_h,  y=0, z=  dir.z*tile_h})
            local pa = project_vertex(p1)
            local pb = project_vertex(p2)
            local pc = project_vertex(p3)
            local pd = project_vertex(p4)
            if pa and pb and pc and pd then
                draw.Color(path_col[1],path_col[2],path_col[3],path_col[4])
                draw.Triangle(pa.x,pa.y, pb.x,pb.y, pc.x,pc.y)
                draw.Triangle(pa.x,pa.y, pc.x,pc.y, pd.x,pd.y)
            end
        end
    end

    -- Grid overlay (light) - reduced density for clarity/perf
    draw.Color(80, 80, 80, 90)
    for i=1,#grid_lines,2 do
        local line = grid_lines[i]
        local a, b = line[1], line[2]
        local va = world_to_view(a, cam.pos, cam.pitch, cam.yaw)
        local vb = world_to_view(b, cam.pos, cam.pitch, cam.yaw)
        local x1,y1 = project_point(va, viewport, cam.fov, cam.near, cam.far)
        local x2,y2 = project_point(vb, viewport, cam.fov, cam.near, cam.far)
        if x1 and x2 then
            draw.Line(x1, y1, x2, y2)
        end
    end

    -- Draw test cubes (wireframe)
    draw.Color(200, 200, 200, 220)
    for _, cube in ipairs(test_cubes) do
        for __, line in ipairs(cube) do
            local a, b = line[1], line[2]
            local va = world_to_view(a, cam.pos, cam.pitch, cam.yaw)
            local vb = world_to_view(b, cam.pos, cam.pitch, cam.yaw)
            local x1,y1 = project_point(va, viewport, cam.fov, cam.near, cam.far)
            local x2,y2 = project_point(vb, viewport, cam.fov, cam.near, cam.far)
            if x1 and x2 then
                draw.Line(x1, y1, x2, y2)
            end
        end
    end

    -- Simple ground-projected shadows (drawn BEFORE buildings/trees so they don't overlay them)
    local shadow_col = {0, 0, 0, 60}
    local function draw_shadow_of_tri(p0, p1, p2)
        -- Project along sun direction onto y=0 plane
        local L = lighting.sun_dir
        local function proj_to_ground(p)
            if L.y >= -0.0001 then return nil end -- avoid division by zero when sun is overhead or up
            local t = -p.y / L.y
            return { x = p.x + L.x * t, y = 0, z = p.z + L.z * t }
        end
        local s0 = proj_to_ground(p0)
        local s1 = proj_to_ground(p1)
        local s2 = proj_to_ground(p2)
        if not (s0 and s1 and s2) then return end
        local v0 = project_vertex(s0)
        local v1 = project_vertex(s1)
        local v2 = project_vertex(s2)
        if v0 and v1 and v2 then
            draw.Color(shadow_col[1],shadow_col[2],shadow_col[3],shadow_col[4])
            draw.Triangle(v0.x,v0.y, v1.x,v1.y, v2.x,v2.y)
        end
    end

    local function draw_mesh_shadows(mesh)
        for _, tri in ipairs(mesh) do
            draw_shadow_of_tri(tri[1], tri[2], tri[3])
        end
    end

    for _, b in ipairs(world.buildings) do draw_mesh_shadows(b) end
    for _, t in ipairs(world.trees) do draw_mesh_shadows(t) end

    -- Draw skyscrapers/buildings
    for _, b in ipairs(world.buildings) do
        draw_mesh(b)
    end

    -- Draw trees
    for _, t in ipairs(world.trees) do
        draw_mesh(t)
    end

    -- Sun (simple disc in sky)
    do
        local sun = world.sun
        local pv = project_vertex(sun.position)
        if pv then
            local r = 8
            draw.Color(sun.color[1],sun.color[2],sun.color[3],sun.color[4])
            draw.FilledRect(pv.x-r, pv.y-r, pv.x+r, pv.y+r)
        end
    end

    -- draw_axes() -- disabled per request

    -- Reset scissor to full screen
    do
        local sw, sh = draw.GetScreenSize()
        draw.SetScissorRect(0, 0, sw, sh)
    end

    -- Info text (outside scissor so it's always readable on title area)
    local info_x = viewport.x + 8
    local info_y = viewport.y + 8
    -- Debug info with shadow for readability
    local function shadow_text(x,y, msg)
        draw_text(x+1, y+1, msg, 0,0,0,255, font_small)
        draw_text(x, y, msg, 255,255,255,255, font_small)
    end
    shadow_text(info_x, info_y, string.format("pos:  x: %.2f  y: %.2f  z: %.2f", cam.pos.x, cam.pos.y, cam.pos.z))
    shadow_text(info_x, info_y+16, string.format("ang:  pitch: %.1f  yaw: %.1f", cam.pitch, cam.yaw))
    shadow_text(info_x, info_y+32, "WASD/QE move, RMB look, Wheel zoom, Shift/Ctrl speed")
end

-- Frame timing
local last_time = globals.RealTime()

local function on_draw()
    -- delta time
    local now = globals.RealTime()
    local dt = math.max(0.0, math.min(0.1, now - last_time))
    last_time = now

    -- Handle inputs regardless, since toggle is global
    handle_input(dt)

    if not visible then
        return
    end

    -- Window interactions: dragging and resizing
    do
        local mx, my = input.GetMousePos()

        -- Hit-test for resize zones
        local left   = mx >= viewport.x-RESIZE_MARGIN and mx <= viewport.x+RESIZE_MARGIN and my >= viewport.y-22 and my <= viewport.y+viewport.h
        local right  = mx >= viewport.x+viewport.w-RESIZE_MARGIN and mx <= viewport.x+viewport.w+RESIZE_MARGIN and my >= viewport.y-22 and my <= viewport.y+viewport.h
        local top    = my >= (viewport.y-22-RESIZE_MARGIN) and my <= (viewport.y-22+RESIZE_MARGIN) and mx >= viewport.x and mx <= viewport.x+viewport.w
        local bottom = my >= viewport.y+viewport.h-RESIZE_MARGIN and my <= viewport.y+viewport.h+RESIZE_MARGIN and mx >= viewport.x and mx <= viewport.x+viewport.w

        -- Initiate resize on LMB if on any edge/corner
        if input.IsButtonPressed(VK.MOUSE_LEFT) and (left or right or top or bottom) then
            resizing = true
            resize_start = {
                mx = mx, my = my,
                win_x = viewport.x, win_y = viewport.y,
                win_w = viewport.w, win_h = viewport.h,
                left = left, right = right, top = top, bottom = bottom
            }
        elseif input.IsButtonReleased(VK.MOUSE_LEFT) then
            resizing = false
            resize_start = nil
        end

        if resizing and resize_start then
            local dx = mx - resize_start.mx
            local dy = my - resize_start.my
            local new_x = resize_start.win_x
            local new_y = resize_start.win_y
            local new_w = resize_start.win_w
            local new_h = resize_start.win_h

            if resize_start.left then
                new_x = new_x + dx
                new_w = new_w - dx
            end
            if resize_start.right then
                new_w = new_w + dx
            end
            if resize_start.top then
                new_y = new_y + dy
                new_h = new_h - dy
            end
            if resize_start.bottom then
                new_h = new_h + dy
            end

            -- Enforce minimums
            new_w = math.max(MIN_W, new_w)
            new_h = math.max(MIN_H, new_h)

            -- Clamp to screen bounds
            local sw, sh = draw.GetScreenSize()
            new_x = math.max(0, math.min(sw - new_w, new_x))
            new_y = math.max(22, math.min(sh - new_h, new_y))

            viewport.x, viewport.y, viewport.w, viewport.h = new_x, new_y, new_w, new_h
        end

        -- Drag title bar if not resizing
        if not resizing then
            local title_x1, title_y1 = viewport.x, viewport.y-22
            local title_x2, title_y2 = viewport.x + viewport.w, viewport.y-2
            local inside_title = mx > title_x1 and my > title_y1 and mx < title_x2 and my < title_y2

            if input.IsButtonPressed(VK.MOUSE_LEFT) and inside_title then
                dragging = true
                drag_off_x = mx - viewport.x
                drag_off_y = my - (viewport.y-22)
            elseif input.IsButtonReleased(VK.MOUSE_LEFT) then
                dragging = false
            end

            if dragging then
                local new_x = mx - drag_off_x
                local new_y = my - drag_off_y + 22 -- convert title-top to viewport.y
                -- Clamp to screen
                local sw, sh = draw.GetScreenSize()
                new_x = math.max(0, math.min(sw - viewport.w, new_x))
                new_y = math.max(22, math.min(sh - viewport.h, new_y))
                viewport.x = new_x
                viewport.y = new_y
            end
        end
    end

    draw.SetFont(font)
    draw_viewport()
end

callbacks.Register("Draw", on_draw)

print("CustomGraphics3D.lua loaded. Press Numpad * to toggle the 3D viewport.")
