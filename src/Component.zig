const std = @import("std");
const c = @import("c");
const AnyPrimitive = @import("any_primitive.zig").AnyPrimitive;

const Component = @This();

blueprint: *const Component.Blueprint,
properties: []Property,

pub fn fromBlueprint(gpa: std.mem.Allocator, blueprint: *const Component.Blueprint) !Component {
    const properties = try gpa.alloc(Property, blueprint.properties.len);
    for (properties, blueprint.properties) |*p, *blueprint_prop| {
        p.blueprint = blueprint_prop;
        p.value = try .fromBlueprint(gpa, blueprint_prop.default);
    }

    return .{
        .blueprint = blueprint,
        .properties = properties,
    };
}

pub const Blueprint = struct {
    // builtin blueprints are treated differently, ie non-editable property attributes, editor controls, etc
    type: Type,
    properties: []const Property.Blueprint,

    pub const transform_bp: Component.Blueprint = .{
        .type = .transform,
        .properties = &.{
            .{ .name = "position", .default = .{ .array = .{ .float = &.{ 0, 0, 0 } } } },
            .{ .name = "rotation", .default = .{ .array = .{ .float = &.{ 0, 0, 0 } } } },
            .{ .name = "scale", .default = .{ .array = .{ .float = &.{ 1, 1, 1 } } } },
        },
    };

    pub const model_bp: Component.Blueprint = .{
        .type = .model,
        .properties = &.{
            .{ .name = "path", .default = .{ .string = .{ .value = "", .multiline = false } } },
        },
    };

    pub const dynamic_bp: Component.Blueprint = .{
        .type = .dynamic,
        .properties = &.{},
    };

    pub const test_bp: Component.Blueprint = .{
        .type = .{ .custom = "Test" },
        .properties = &.{
            .{ .name = "SignedInt", .default = .{ .integer = .{ .value = 0, .min = 0, .max = 255 } } },
            .{ .name = "Float", .default = .{ .float = 230.4 } },
            .{ .name = "Bool", .default = .{ .bool = false } },
            .{ .name = "String", .default = .{ .string = .{ .value = "eh", .multiline = false } } },
            .{ .name = "StringMultiline", .default = .{ .string = .{ .value = "", .multiline = true } } },
            .{ .name = "SignedIntArray", .default = .{ .array = .{ .integer = &.{ .fullRange(0), .fullRange(-1), .fullRange(35) } } } },
            .{ .name = "FloatArray", .default = .{ .array = .{ .float = &.{ 0, 1, 0 } } } },
            .{ .name = "BoolArray", .default = .{ .array = .{ .bool = &.{ false, true, false } } } },
            .{ .name = "StringArray", .default = .{ .array = .{ .string = &.{ .init("a"), .init("b"), .init("c") } } } },
            .{ .name = "LongFloatArray", .default = .{ .array = .{ .float = &.{ 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 2, 0, 3 } } } },
            .{ .name = "EmptyArray", .default = .{ .array = .{ .float = &.{} } } },
        },
    };

    pub const empty_bp: Component.Blueprint = .{
        .type = .{ .custom = "Empty" },
        .properties = &.{},
    };

    pub fn name(self: Component.Blueprint) [:0]const u8 {
        return switch (self.type) {
            .transform => "Transform",
            .model => "Model",
            .dynamic => "Dynamic",
            .custom => |n| n,
        };
    }

    pub fn dupe(gpa: std.mem.Allocator, bp: Component.Blueprint) !*Component.Blueprint {
        const ptr = try gpa.create(Component.Blueprint);
        ptr.* = bp;
        return ptr;
    }

    pub const Type = union(enum) {
        transform,
        model,
        dynamic,
        custom: [:0]const u8,

        pub fn fromName(bp_name: [:0]const u8) Type {
            if (std.mem.eql(u8, bp_name, "Transform")) {
                return .transform;
            } else if (std.mem.eql(u8, bp_name, "Model")) {
                return .model;
            } else if (std.mem.eql(u8, bp_name, "Dynamic")) {
                return .dynamic;
            }
            return .{ .custom = bp_name };
        }

        pub fn eql(a: Type, b: Type) bool {
            const a_tag = std.meta.activeTag(a);
            if (a_tag != std.meta.activeTag(b)) return false;

            return switch (a) {
                .transform, .model, .dynamic => b == a_tag,
                .custom => |n| std.mem.eql(u8, n, b.custom),
            };
        }
    };
};

pub const Property = struct {
    blueprint: *const Property.Blueprint,
    value: AnyPrimitive,

    pub const Blueprint = struct {
        name: [:0]const u8,
        default: AnyPrimitive.Blueprint,

        const FormatValue = struct {
            tag: AnyPrimitive.Type,
            value: AnyPrimitive,

            pub fn format(data: FormatValue, writer: *std.Io.Writer) std.Io.Writer.Error!void {
                switch (data.tag) {
                    .string => try writer.print("{s}\x00", .{data.value.string.items}),
                    .bool => try writer.writeAll(if (data.value.bool) "\x01" else "\x00"),
                    inline else => |t| try writer.print("{any}\x00", .{@field(data.value, @tagName(t))}),
                }
            }
        };

        fn PropertyInput(buf_len: usize) type {
            return struct {
                buf: [buf_len]u8 = undefined,
                // work on synced later
                //editing_synced: bool = false,

                fn init(editing: []const *Component, input_tag: AnyPrimitive.Type, original: AnyPrimitive) @This() {
                    var self: @This() = .{
                        .buf = undefined,
                        //.editing_synced = editing.len == 1,
                    };

                    var buf_writer = std.Io.Writer.fixed(&self.buf);
                    const format_value: FormatValue = .{
                        .tag = input_tag,
                        .value = original,
                    };
                    buf_writer.print("{f}", .{format_value}) catch @panic("we've underestimated how big this shit can get");

                    if (editing.len > 1 and input_tag != .bool) {
                        buf_writer.end = 0;
                        buf_writer.writeAll("-\x00") catch unreachable;
                    }

                    //
                    //for (editing) |edit| {
                    //    self.editing_synced = self.editing_synced or use_dash_if_not_synced: {
                    //        const prop_prim = &edit.properties[index].value;

                    //        if (switch (edit.properties[index].blueprint.default) {
                    //            // arbitrary "too long to bother" for multi-select with strings
                    //            .string => prop_prim.string.writer.buffered().len > 20 or !std.mem.eql(u8, prop_prim.string.writer.buffered(), original.string.writer.buffered()),
                    //            .array => prop_prim.array.eql(original.array),
                    //            inline else => |_, val_tag| @field(prop_prim, @tagName(val_tag)) != @field(original, @tagName(val_tag)),
                    //        }) {
                    //            buf_writer.end = 0;
                    //            buf_writer.writeAll("-\x00") catch unreachable;
                    //            break :use_dash_if_not_synced true;
                    //        }
                    //        break :use_dash_if_not_synced false;
                    //    };
                    //};

                    return self;
                }

                fn read(self: *@This(), name: [:0]const u8, hint: [:0]const u8, options: struct {
                    size: c.ImVec2 = .{ .x = -0.8, .y = 20 },
                    callback: c.ImGuiInputTextCallback = null,
                    user_data: ?*anyopaque = null,
                    line_type: enum { single_line, multi_line } = .single_line,
                }) ?[]const u8 {
                    const width = if (options.size.x < 0) c.igGetWindowWidth() * -options.size.x else options.size.x;

                    const was_edited = if (options.line_type == .single_line) c.igInputTextEx(
                        name,
                        hint,
                        &self.buf,
                        self.buf.len,
                        .{ .x = width, .y = options.size.y },
                        if (options.callback != null) c.ImGuiInputTextFlags_CallbackCharFilter | c.ImGuiInputTextFlags_CallbackEdit else 0,
                        options.callback,
                        options.user_data,
                    ) else multiline: {
                        c.igPushID_Str(name);
                        defer c.igPopID();

                        c.igText("%s", name.ptr);
                        break :multiline c.igInputTextMultiline(
                            "",
                            &self.buf,
                            self.buf.len,
                            .{ .x = width, .y = options.size.y + 40 },
                            if (options.callback != null) c.ImGuiInputTextFlags_CallbackCharFilter | c.ImGuiInputTextFlags_CallbackEdit else 0,
                            options.callback,
                            options.user_data,
                        );
                    };
                    return if (was_edited) std.mem.sliceTo(&self.buf, 0) else null;
                }

                fn readBool(self: *@This(), name: [:0]const u8) ?bool {
                    var out: bool = self.buf[0] == 1;
                    const was_edited = c.igCheckbox(name, &out);
                    return if (was_edited) out else null;
                }
            };
        }

        fn writeToEditing(index: usize, editing: []const *Component, value: AnyPrimitive) void {
            for (editing) |edit| {
                edit.properties[index].value = value;
            }
        }

        pub fn render(self: Property.Blueprint, gpa: std.mem.Allocator, usable_id: *c_int, index: usize, editing: []const *Component) !void {
            const first_prop = &editing[0].properties[index];

            // TODO: lots of bugs with multi-select im sure, need to account for *all* of their min and max's
            switch (self.default) {
                .integer => |si| integer: {
                    var input: PropertyInput(256) = .init(editing, self.default, first_prop.value);
                    var hint_buf: [128]u8 = undefined;

                    if (input.read(self.name, hintFor(&hint_buf, self.default), .{ .callback = signedIntInput })) |str| {
                        var out_int = std.fmt.parseInt(i64, str, 10) catch break :integer;
                        if (si.min) |min| out_int = @max(min, out_int);
                        if (si.max) |max| out_int = @min(max, out_int);
                        writeToEditing(index, editing, .{ .integer = out_int });
                    }
                },
                .float => float: {
                    var input: PropertyInput(256) = .init(editing, self.default, first_prop.value);
                    var hint_buf: [128]u8 = undefined;

                    if (input.read(self.name, hintFor(&hint_buf, self.default), .{ .callback = floatInput })) |str| {
                        const out_float = std.fmt.parseFloat(f32, str) catch break :float;
                        writeToEditing(index, editing, .{ .float = out_float });
                    }
                },
                .bool => {
                    var input: PropertyInput(1) = .init(editing, self.default, first_prop.value);

                    if (input.readBool(self.name)) |out| {
                        writeToEditing(index, editing, .{ .bool = out });
                    }
                },
                .string => {
                    var input: PropertyInput(256) = .init(editing, self.default, first_prop.value);

                    if (input.read(self.name, "string", .{ .line_type = if (self.default.string.multiline) .multi_line else .single_line })) |str| {
                        for (editing) |edit| {
                            edit.properties[index].value.string.clearRetainingCapacity();
                            try edit.properties[index].value.string.appendSlice(gpa, str);
                            try edit.properties[index].value.string.append(gpa, 0);
                        }
                    }
                },
                .array => {
                    var hint_buf: [128]u8 = undefined;

                    c.igText("%s", self.name.ptr);

                    switch (self.default.array) {
                        // array of arrays
                        .array => {},
                        inline else => |values, array_tag| for (0..values.len) |i| {
                            var input: PropertyInput(if (array_tag == .bool) 1 else 256) = .init(editing, self.default.array, first_prop.value.array.wrapElement(array_tag, i));
                            const width = (c.igGetWindowWidth() / @as(f32, @floatFromInt(values.len))) - 15;

                            if (i > 0) {
                                const i_f: f32 = @floatFromInt(i);
                                c.igSameLine(i_f * width + 7.5, i_f * 5);
                            }

                            c.igPushID_Int(usable_id.*);
                            defer c.igPopID();

                            usable_id.* += 1;

                            switch (array_tag) {
                                .array => unreachable,
                                .bool => if (input.readBool("")) |value| {
                                    for (editing) |edit| edit.properties[index].value.array.bool[i] = value;
                                },
                                else => if (input.read("", hintFor(&hint_buf, self.default.array.wrapElement(array_tag, i)), .{
                                    .size = .{ .x = width, .y = 20 },
                                    .callback = switch (array_tag) {
                                        .integer => signedIntInput,
                                        .float => floatInput,
                                        else => null,
                                    },
                                })) |str| switch (array_tag) {
                                    .integer => integer: {
                                        const out_int = std.fmt.parseInt(i64, str, 10) catch break :integer;
                                        for (editing) |edit| edit.properties[index].value.array.integer[i] = out_int;
                                    },
                                    .float => float: {
                                        const out_float = std.fmt.parseFloat(f32, str) catch break :float;
                                        for (editing) |edit| edit.properties[index].value.array.float[i] = out_float;
                                    },
                                    .string => {
                                        for (editing) |edit| {
                                            const edit_str = &edit.properties[index].value.array.string[i];
                                            edit_str.clearRetainingCapacity();
                                            try edit_str.appendSlice(gpa, str);
                                            try edit_str.append(gpa, 0);
                                        }
                                    },
                                    .array => @panic("I DONT KNOOWWW"),
                                    .bool => unreachable,
                                },
                            }
                        },
                    }
                },
            }
        }

        fn hintFor(buf: []u8, bp_type: AnyPrimitive.Blueprint) [:0]const u8 {
            return switch (bp_type) {
                // TODO: just don't print anything if the min/max is null
                .integer => |si| std.fmt.bufPrintZ(buf, "({}) {?} ..= {?}\x00", .{ si.value, si.min, si.max }) catch @panic("these bitches are big"),
                .float => |f| std.fmt.bufPrintZ(buf, "({})", .{f}) catch unreachable,
                .string => "string",
                .array => unreachable,
                .bool => unreachable,
            };
        }

        fn signedIntInput(data_maybe: ?*c.ImGuiInputTextCallbackData) callconv(.c) c_int {
            const data = data_maybe.?;

            switch (data.EventFlag) {
                c.ImGuiInputTextFlags_CallbackCharFilter => {
                    if (data.EventChar != '-' and (data.EventChar < '0' or data.EventChar > '9'))
                        return 1;
                },
                else => {},
            }

            return 0;
        }

        fn floatInput(data_maybe: ?*c.ImGuiInputTextCallbackData) callconv(.c) c_int {
            const data = data_maybe.?;

            switch (data.EventFlag) {
                c.ImGuiInputTextFlags_CallbackCharFilter => {
                    if (data.EventChar != '-' and data.EventChar != '.' and (data.EventChar < '0' or data.EventChar > '9'))
                        return 1;
                },
                else => {},
            }

            return 0;
        }
    };
};
