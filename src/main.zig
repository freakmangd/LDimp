const std = @import("std");
const rl = @import("rl");
const c = @import("c");
const Project = @import("Project.zig");

pub const std_options: std.Options = .{
    .logFn = logFn,
};

var log_string: std.Io.Writer.Allocating = undefined;

fn logFn(comptime message_level: std.log.Level, comptime scope: @TypeOf(.enum_literal), comptime format: []const u8, args: anytype) void {
    log_string.writer.print(format ++ "\n\x00", args) catch std.log.defaultLog(.err, scope, "Failed to write to gui log", .{});
    log_string.writer.end -= 1;
    std.log.defaultLog(message_level, scope, format, args);
}

const max_move_speed: f32 = 20;

pub fn main() !void {
    var dba: std.heap.DebugAllocator(.{
        .stack_trace_frames = 15,
    }) = .{};
    defer _ = dba.deinit();
    const gpa = dba.allocator();

    log_string = try .initCapacity(gpa, 1);
    defer log_string.deinit();

    log_string.writer.buffer[0] = 0;

    rl.InitWindow(1280, 720, "lol");
    defer rl.CloseWindow();

    rl.SetExitKey(.null);

    // Setup Dear ImGui context
    _ = c.igCreateContext(null);
    defer c.igDestroyContext(null);

    const ioptr: *c.ImGuiIO = c.igGetIO();
    ioptr.ConfigFlags |= c.ImGuiConfigFlags_NavEnableKeyboard;
    ioptr.ConfigFlags |= c.ImGuiConfigFlags_NavEnableGamepad;
    ioptr.ConfigFlags |= c.ImGuiConfigFlags_DockingEnable;
    ioptr.ConfigFlags |= c.ImGuiConfigFlags_ViewportsEnable;

    c.igStyleColorsDark(null);

    _ = c.ImGui_ImplRaylib_Init();
    defer c.ImGui_ImplRaylib_Shutdown();

    _ = c.ImFontAtlas_AddFontDefault(ioptr.Fonts, null);
    c.rligSetupFontAwesome();
    c.ImGui_ImplRaylib_BuildFontAtlas();

    var viewport_cam: rl.Camera3D = .{
        .position = .{ .x = -2, .y = 1 },
        .fovy = 75,
        .up = .up,
        .projection = .perspective,
    };
    const start_forward = viewport_cam.target.sub(viewport_cam.position).normalize();
    var cam_yaw: f32 = std.math.atan2(start_forward.z, start_forward.x);
    var cam_pitch: f32 = std.math.asin(start_forward.y);

    var overlay_tex: rl.RenderTexture = .init(rl.GetScreenWidth(), rl.GetScreenHeight());
    defer overlay_tex.deinit();

    var project: Project = try .init(gpa);
    defer project.deinit(gpa);

    if (@import("builtin").mode == .Debug) {
        try project.blueprints.put(gpa, "Test", try .dupe(gpa, .test_bp));
        try project.blueprints.put(gpa, "Empty", try .dupe(gpa, .empty_bp));
    }

    project.loaded_scene = .{};

    var ui_ctx: UiContext = .{};

    while (!rl.WindowShouldClose()) {
        const mouse_pos = rl.GetMousePosition();
        ui_ctx.mouse_state.newFrame();
        _ = c.ImGui_ImplRaylib_ProcessEvents();

        c.ImGui_ImplRaylib_NewFrame();
        c.igNewFrame();

        const io = c.igGetIO().?.*;
        if (io.WantCaptureMouse) {
            ui_ctx.mouse_state.eaten = true;
        }

        if (project.loaded_scene) |*scene| {
            try renderUiForScene(gpa, project, scene, &ui_ctx);

            if (ui_ctx.render_context_menu == .no and !rl.IsMouseButtonDown(.right) and modifierPressed(&.{.left_control}, .e)) {
                ui_ctx.render_context_menu = .first_frame;
                c.igSetNextWindowPos(.{ .x = mouse_pos.x, .y = mouse_pos.y }, 0, .{});
            }

            if (ui_ctx.render_context_menu != .no) {
                try renderContextMenu(gpa, project, scene, &ui_ctx);
            }

            if (ui_ctx.dragging_transform) |dt| {
                const mouse_ray = rl.GetMouseRay(mouse_pos, viewport_cam);
                mouse_ray.position.add(mouse_ray.direction.scale(dt.len_to_cam));

                if (dt.drag_axes[0])
                    dt.position_ptr[0] = dt.original_transform[0] + (rl.GetMousePosition().x - dt.original_mouse_pos.x) * 0.1;
                if (dt.drag_axes[1])
                    dt.position_ptr[1] = dt.original_transform[1] + (rl.GetMousePosition().y - dt.original_mouse_pos.y) * 0.1;
                if (dt.drag_axes[2])
                    dt.position_ptr[2] = dt.original_transform[2] + (rl.GetMousePosition().x - dt.original_mouse_pos.x) * 0.1;

                if (ui_ctx.mouse_state.peekLeftIs(.released)) {
                    ui_ctx.dragging_transform = null;
                }
            }

            if (rl.IsKeyPressed(.escape) or ui_ctx.mouse_state.peekLeftIs(.released)) {
                ui_ctx.render_context_menu = .no;
            }
        }

        c.igRender();

        if (ui_ctx.mouse_state.rightIs(.pressed)) {
            rl.DisableCursor();
        } else if (ui_ctx.mouse_state.rightIs(.released)) {
            rl.EnableCursor();
        }

        if (rl.IsCursorHidden() and ui_ctx.mouse_state.rightIs(.down)) {
            var movement: rl.Vector3 = .{
                .x = x: {
                    var x: f32 = 0;
                    if (rl.IsKeyDown(.a)) x -= 1;
                    if (rl.IsKeyDown(.d)) x += 1;
                    break :x x;
                },
                .z = z: {
                    var z: f32 = 0;
                    if (rl.IsKeyDown(.s)) z -= 1;
                    if (rl.IsKeyDown(.w)) z += 1;
                    break :z z;
                },
            };
            movement = movement.normalize();

            const mouseDelta = rl.GetMouseDelta();
            const sensitivity = 0.005;

            cam_yaw += mouseDelta.x * sensitivity;
            cam_pitch -= mouseDelta.y * sensitivity;

            var forward: rl.Vector3 = .{
                .x = @cos(cam_yaw) * @cos(cam_pitch),
                .y = @sin(cam_pitch),
                .z = @sin(cam_yaw) * @cos(cam_pitch),
            };
            forward = forward.normalize();

            const up = viewport_cam.up.normalize();
            const right = forward.cross(up).normalize();

            var move_speed = max_move_speed;
            if (rl.IsKeyDown(.left_shift)) move_speed = max_move_speed * 2;

            var desired = right.scale(movement.x * move_speed).add(forward.scale(movement.z * move_speed));
            if (rl.IsKeyDown(.left_control)) desired.y = -move_speed;
            if (rl.IsKeyDown(.space)) desired.y += move_speed;
            desired = desired.scale(rl.GetFrameTime());

            viewport_cam.position = viewport_cam.position.add(desired);
            viewport_cam.target = viewport_cam.position.add(forward);
        }

        if (project.loaded_scene) |*scene| render3dOverlay(scene, viewport_cam, &overlay_tex, &ui_ctx);

        rl.BeginDrawing();
        defer rl.EndDrawing();

        rl.ClearBackground(.black);

        {
            rl.BeginMode3D(viewport_cam);
            defer rl.EndMode3D();

            if (project.loaded_scene) |*scene| render3dScene(scene);
        }

        rl.DrawTextureRec(overlay_tex.texture, .{
            .width = @floatFromInt(overlay_tex.texture.width),
            .height = @floatFromInt(-overlay_tex.texture.height),
        }, .{}, .white);

        c.ImGui_ImplRaylib_RenderDrawData(c.igGetDrawData());
    }
}

const UiContext = struct {
    const PopupState = enum { no, first_frame, yes };

    mouse_state: MouseState = .{},

    adding_component: PopupState = .no,
    adding_component_idx: usize = 0,

    render_context_menu: PopupState = .no,

    dragging_transform: ?struct {
        drag_axes: [3]bool,
        position_ptr: *[3]f32,
        original_transform: [3]f32,
        original_mouse_pos: rl.Vector2,
        len_to_cam: f32,
    } = null,
};

const MouseState = struct {
    eaten: bool = false,
    left_state: std.EnumSet(LeftRightState) = .initEmpty(),
    right_state: std.EnumSet(LeftRightState) = .initEmpty(),

    const LeftRightState = enum {
        pressed,
        down,
        released,
    };

    pub fn newFrame(self: *MouseState) void {
        self.eaten = false;
        self.left_state.setPresent(.pressed, rl.IsMouseButtonPressed(.left));
        self.left_state.setPresent(.down, rl.IsMouseButtonDown(.left));
        self.left_state.setPresent(.released, rl.IsMouseButtonReleased(.left));
        self.right_state.setPresent(.pressed, rl.IsMouseButtonPressed(.right));
        self.right_state.setPresent(.down, rl.IsMouseButtonDown(.right));
        self.right_state.setPresent(.released, rl.IsMouseButtonReleased(.right));
    }

    pub fn leftIs(self: *MouseState, state: LeftRightState) bool {
        if (self.eaten) return false;
        if (self.peekLeftIs(state)) self.eaten = true;
        return self.peekLeftIs(state);
    }

    pub fn peekLeftIs(self: MouseState, state: LeftRightState) bool {
        return self.left_state.contains(state);
    }

    pub fn rightIs(self: *MouseState, state: LeftRightState) bool {
        if (self.eaten) return false;
        if (self.peekRightIs(state)) self.eaten = true;
        return self.peekRightIs(state);
    }

    pub fn peekRightIs(self: *MouseState, state: LeftRightState) bool {
        return self.right_state.contains(state);
    }
};

fn modifierPressed(modifiers: []const rl.KeyboardKey, final_press: rl.KeyboardKey) bool {
    if (!rl.IsKeyPressed(final_press)) return false;

    var is_pressed = true;
    for (modifiers) |mod| is_pressed = is_pressed and rl.IsKeyDown(mod);
    return is_pressed;
}

fn renderUiForScene(gpa: std.mem.Allocator, project: Project, scene: *Project.Scene, ui_ctx: *UiContext) !void {
    if (c.igBegin("Entities", null, 0)) {
        var window_pos: c.ImVec2, var window_size: c.ImVec2 = .{ undefined, undefined };
        c.igGetWindowPos(&window_pos);
        c.igGetWindowSize(&window_size);

        if (!rl.IsKeyDown(.left_shift) and rl.IsMouseButtonReleased(.left) and rl.CheckCollisionPointRec(rl.GetMousePosition(), .{
            .x = window_pos.x,
            .y = window_pos.y,
            .width = window_size.x,
            .height = window_size.y,
        })) {
            scene.selected_entities.clearRetainingCapacity();
            scene.selected_components.clearRetainingCapacity();
        }

        if (!rl.IsMouseButtonDown(.right) and modifierPressed(&.{.left_control}, .n) or c.igButton("New Entity", .{ .x = -1, .y = 20 })) {
            try scene.entities.append(gpa, .{ .name = try gpa.dupeZ(u8, "NewEntity") });
            try scene.selected_entities.put(gpa, scene.entities.items.len - 1, {});
        }

        for (scene.entities.items, 0..) |*ent, i| {
            c.igPushID_Int(@intCast(i));
            defer c.igPopID();

            _ = try selectableFromMap(gpa, ent.name, &scene.selected_entities, i);

            var comp_iter = ent.components.iterator(0);
            var comp_i: usize = 0;
            while (comp_iter.next()) |comp| : (comp_i += 1) {
                c.igPushID_Int(@intCast(comp_i));
                defer c.igPopID();

                _ = c.igInvisibleButton("leftpad", .{ .x = 20, .y = 1 }, 0);
                c.igSameLine(20, 0);

                _ = try selectableFromMap(gpa, comp.blueprint.name(), &scene.selected_components, comp);
            }
        }
    }

    c.igEnd();

    if (!rl.IsMouseButtonDown(.right) and rl.IsKeyDown(.left_control) and rl.IsKeyPressed(.a) and scene.selected_entities.count() > 0) ui_ctx.adding_component = .first_frame;
    if (ui_ctx.adding_component != .no and (rl.IsKeyPressed(.escape) or scene.selected_entities.count() == 0)) ui_ctx.adding_component = .no;

    _ = c.igBegin("Inspector", null, 0);

    if (scene.selected_components.count() > 0) {
        const bp = scene.selected_components.keys()[0].blueprint;

        c.igText("%s", bp.name().ptr);

        var usable_id: c_int = 0;
        for (bp.properties, 0..) |*prop, i| {
            try prop.render(gpa, &usable_id, i, scene.selected_components.keys());
        }
    }

    c.igEnd();

    if (ui_ctx.adding_component != .no and c.igBegin("Add Component", null, 0)) {
        var component_buf: [128]u8 = undefined;
        component_buf[0] = 0;

        _ = c.igPushItemWidth(-1);
        defer c.igPopItemWidth();

        const width = c.igGetWindowWidth();

        if (ui_ctx.adding_component == .first_frame) c.igSetKeyboardFocusHere(0);
        _ = c.igInputTextWithHint("##component_name", "Component Name", &component_buf, component_buf.len, 0, null, null);

        const bp_names = try gpa.dupe([]const u8, project.blueprints.keys());
        defer gpa.free(bp_names);

        if (rl.IsKeyPressed(.down) or rl.IsKeyPressedRepeat(.down)) {
            ui_ctx.adding_component_idx = @min(bp_names.len - 1, ui_ctx.adding_component_idx + 1);
        } else if (rl.IsKeyPressed(.up) or rl.IsKeyPressedRepeat(.up)) {
            ui_ctx.adding_component_idx = @max(0, ui_ctx.adding_component_idx - 1);
        }

        std.mem.sort([]const u8, bp_names, std.mem.sliceTo(&component_buf, 0), struct {
            fn lessThan(prompt: []const u8, a: []const u8, b: []const u8) bool {
                return score(prompt, a) > score(prompt, b);
            }
        }.lessThan);

        if (rl.IsKeyPressed(.enter)) {
            for (scene.selected_entities.keys()) |ent_idx| {
                try scene.entities.items[ent_idx].components.append(
                    gpa,
                    try .fromBlueprint(gpa, project.componentBlueprint(.fromName(@ptrCast(bp_names[ui_ctx.adding_component_idx]))).?),
                );
            }
        }

        for (bp_names, 0..) |bp_name, i| {
            if (i == ui_ctx.adding_component_idx) {
                var pos: c.ImVec2 = undefined;
                c.igGetCursorScreenPos(&pos);

                var text_size: c.ImVec2 = undefined;
                c.igCalcTextSize(&text_size, bp_name.ptr, null, false, 100);

                const draw_list = c.igGetWindowDrawList();
                c.ImDrawList_AddRectFilled(draw_list, pos, .{
                    .x = pos.x + width - 16,
                    .y = pos.y + text_size.y + 8,
                }, 0x66FF8800, 0, 0);

                c.igSetCursorScreenPos(.{ .x = pos.x + 4, .y = pos.y + 4 });
            }

            c.igText("%s", bp_name.ptr);
        }
    }

    if (ui_ctx.adding_component != .no) c.igEnd();

    if (c.igBegin("Log", null, 0)) {
        _ = c.igBeginChild_Str("scrolling", .{}, 0, c.ImGuiWindowFlags_HorizontalScrollbar);
        c.igTextWrapped("%s", log_string.written().ptr);
        if (c.igGetScrollY() >= c.igGetScrollMaxY()) {
            c.igSetScrollHereY(1.0);
        }
        c.igEndChild();
    }
    c.igEnd();
}

pub fn score(prompt: []const u8, line: []const u8) f32 {
    if (prompt.len > line.len) return 0;
    if (prompt.len == 0) return 1;

    var hits: f32 = 0;

    if (prompt[0] == line[0]) {
        hits += @floatFromInt(line.len);
    }

    var pi: usize = 0;
    var li: usize = 0;

    var prev_hit: bool = false;
    while (pi < prompt.len and li < line.len) : ({
        li += 1;
    }) {
        if (std.ascii.toLower(prompt[pi]) == std.ascii.toLower(line[li])) {
            hits += 1;
            pi += 1;
            if (prev_hit) {
                hits += @floatFromInt(line.len);
            }
            prev_hit = true;
        } else if (std.ascii.toLower(prompt[0]) == std.ascii.toLower(line[li])) {
            hits = @max(hits, score(prompt, line[li..]));
        } else prev_hit = false;
    }

    if (pi != prompt.len) return 0;

    return hits / @as(f32, @floatFromInt(line.len));
}

fn renderContextMenu(gpa: std.mem.Allocator, project: Project, scene: *Project.Scene, ui_ctx: *UiContext) !void {
    if (c.igBegin("Actions", null, c.ImGuiWindowFlags_AlwaysAutoResize | c.ImGuiWindowFlags_NoTitleBar)) {
        if (c.igButton("Export", .{ .x = 100, .y = 30 })) export_level: {
            const out_file = std.fs.cwd().createFile("test.level", .{}) catch |err| {
                std.log.err("Failed to create file to export level to: {}", .{err});
                break :export_level;
            };
            defer out_file.close();

            var buf: [128]u8 = undefined;
            var file_writer = out_file.writer(&buf);

            scene.write(&file_writer.interface, if (@import("builtin").mode == .Debug) .indent_2 else .minified) catch |err| {
                std.log.err("Failed to write scene to file: {}", .{err});
                break :export_level;
            };
            file_writer.end() catch |err| {
                std.log.err("Failed to end writing scene to file: {}", .{err});
                break :export_level;
            };

            ui_ctx.render_context_menu = .no;
        }
        if (c.igButton("Import", .{ .x = -1, .y = 30 })) import_level: {
            const out_file = std.fs.cwd().openFile("test.level", .{}) catch |err| {
                std.log.err("Failed to open file to import level from: {}", .{err});
                break :import_level;
            };
            defer out_file.close();

            var buf: [128]u8 = undefined;
            var file_reader = out_file.reader(&buf);

            const new_scene: Project.Scene = Project.Scene.read(gpa, &file_reader.interface, project) catch |err| {
                std.log.err("Failed to create scene from file: {}", .{err});
                break :import_level;
            };

            scene.deinit(gpa);
            scene.* = new_scene;

            ui_ctx.render_context_menu = .no;
        }
    }
    c.igEnd();
}

fn render3dScene(scene: *Project.Scene) void {
    for (0..10) |x| {
        const x_f: f32 = @floatFromInt(x);
        rl.DrawLine3D(.{ .x = x_f - 5, .z = -5 }, .{ .x = x_f - 5, .z = 5 }, .alpha(.white, 0.5));
    }
    for (0..10) |z| {
        const z_f: f32 = @floatFromInt(z);
        rl.DrawLine3D(.{ .z = z_f - 5, .x = -5 }, .{ .z = z_f - 5, .x = 5 }, .alpha(.white, 0.5));
    }

    for (scene.entities.items) |ent| {
        var comp_iter = ent.components.constIterator(0);

        var transform: ?struct {
            pos: []const f32,
            rot: []const f32,
            scale: []const f32,
        } = null;
        var has_model = false;

        while (comp_iter.next()) |comp| {
            switch (comp.blueprint.type) {
                .model => has_model = true,
                .transform => {
                    transform = .{
                        .pos = comp.properties[0].value.array.float,
                        .rot = comp.properties[1].value.array.float,
                        .scale = comp.properties[2].value.array.float,
                    };
                },
                else => {},
            }
        }

        if (has_model and transform != null) {
            const tr = transform.?;
            rl.DrawCubeV(@bitCast(tr.pos[0..3].*), @bitCast(tr.scale[0..3].*), .red);
        }
    }
}

fn render3dOverlay(scene: *Project.Scene, cam: rl.Camera3D, overlay_tex: *rl.RenderTexture, ui_ctx: *UiContext) void {
    const mouse_ray = rl.GetMouseRay(rl.GetMousePosition(), cam);

    overlay_tex.beginMode();
    defer overlay_tex.endMode();

    rl.ClearBackground(.{});

    cam.beginMode();
    defer cam.endMode();

    for (scene.selected_entities.keys()) |ent_i| {
        const pos, const scale = transform_widget: {
            const tr = scene.entities.items[ent_i].getComponentConst(.transform) orelse continue;
            const pos_ptr = tr.properties[0].value.array.float[0..3];
            const pos: rl.Vector3 = @bitCast(pos_ptr.*);
            const scale: rl.Vector3 = @bitCast(tr.properties[2].value.array.float[0..3].*);
            const dist_from_cam = rl.Vector3.distance(pos, cam.position);

            const len = dist_from_cam / 5;
            const radius = dist_from_cam / 100;

            var axes_colors: [3]rl.Color = .{ .red, .green, .blue };

            if (ui_ctx.dragging_transform) |dt| {
                for (dt.drag_axes, &axes_colors) |da, *ac| {
                    if (da) ac.* = .yellow;
                }
            }

            rl.DrawCylinderEx(pos, pos.add(.{ .x = len }), radius, radius, 6, axes_colors[0]);
            rl.DrawCylinderEx(pos, pos.add(.{ .y = len }), radius, radius, 6, axes_colors[1]);
            rl.DrawCylinderEx(pos, pos.add(.{ .z = len }), radius, radius, 6, axes_colors[2]);

            if (ui_ctx.dragging_transform == null and ui_ctx.mouse_state.leftIs(.pressed)) {
                var drag_axes: [3]bool = @splat(false);

                // x drag
                const x_arrow_hit = rl.GetRayCollisionBox(mouse_ray, .{
                    .min = pos.add(.{ .y = -radius, .z = -radius }),
                    .max = pos.add(.{ .x = len, .y = radius, .z = radius }),
                });
                if (x_arrow_hit.hit) {
                    drag_axes = .{ true, false, false };
                }
                // y drag
                const y_arrow_hit = rl.GetRayCollisionBox(mouse_ray, .{
                    .min = pos.add(.{ .x = -radius, .z = -radius }),
                    .max = pos.add(.{ .y = len, .x = radius, .z = radius }),
                });
                if (y_arrow_hit.hit) {
                    drag_axes = .{ false, true, false };
                }
                // z drag
                const z_arrow_hit = rl.GetRayCollisionBox(mouse_ray, .{
                    .min = pos.add(.{ .y = -radius, .x = -radius }),
                    .max = pos.add(.{ .z = len, .y = radius, .x = radius }),
                });
                if (z_arrow_hit.hit) {
                    drag_axes = .{ false, false, true };
                }

                if (@reduce(.Or, @as(@Vector(3, bool), drag_axes))) ui_ctx.dragging_transform = .{
                    .position_ptr = tr.properties[0].value.array.float[0..3],
                    .drag_axes = drag_axes,
                    .original_mouse_pos = rl.GetMousePosition(),
                    .original_transform = @bitCast(pos),
                    .len_to_cam = pos.distance(cam.position),
                };
            }

            break :transform_widget .{ pos, scale };
        };

        model_widget: {
            _ = scene.entities.items[ent_i].getComponentConst(.model) orelse break :model_widget;
            rl.DrawCubeWiresV(pos, scale, .orange);
        }
    }
}

fn selectableFromMap(gpa: std.mem.Allocator, label: [:0]const u8, selected_map: anytype, key: anytype) !bool {
    var content_size: c.ImVec2 = .{};
    c.igGetContentRegionAvail(&content_size);

    const was_selected = selected_map.contains(key);
    var is_selected = was_selected;
    const hit = c.igSelectable_BoolPtr(label, &is_selected, 0, .{ .x = content_size.x, .y = 20 });

    if (was_selected and !is_selected) {
        _ = selected_map.swapRemove(key);
    } else if (!was_selected and is_selected) {
        try selected_map.put(gpa, key, {});
    }

    return hit;
}

fn unreachableIf(comptime condition: bool) noreturn {
    if (!condition) @compileError("Failed to meet condition");
    unreachable;
}

test {
    _ = Project;
}
