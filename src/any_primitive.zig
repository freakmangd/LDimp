const std = @import("std");

pub const AnyPrimitive = union {
    integer: i64,
    float: f32,
    bool: bool,
    string: std.ArrayList(u8),
    array: AnyArray,

    pub const Type = enum {
        integer,
        float,
        bool,
        string,
        array,
    };

    pub fn fromBlueprint(gpa: std.mem.Allocator, blueprint: Blueprint) !AnyPrimitive {
        return switch (blueprint) {
            .integer => |int| .{ .integer = int.value },
            .string => |str| .{ .string = .fromOwnedSlice(try std.fmt.allocPrint(gpa, "{s}\x00", .{str.value})) },
            .array => |array| .{ .array = try .fromBlueprint(gpa, array) },
            inline else => |val, tag| @unionInit(AnyPrimitive, @tagName(tag), val),
        };
    }

    pub fn stringifyCustom(self: AnyPrimitive, tag: Type, stringify: *std.json.Stringify) !void {
        switch (tag) {
            .string => try stringify.write(self.string.items),
            .array => try self.array.stringifyCustom(stringify),
            inline else => |t| try stringify.write(@field(self, @tagName(t))),
        }
    }

    pub fn setFromJson(self: *AnyPrimitive, gpa: std.mem.Allocator, bp: anytype, value: std.json.Value) !void {
        switch (bp.default) {
            .string => {
                self.string.clearRetainingCapacity();
                try self.string.appendSlice(gpa, value.string);
            },
            .array => |bp_array| {
                self.array.deinit(gpa);
                self.array = try .fromJson(gpa, bp_array, value.array);
            },
            .float => self.float = @floatCast(value.float),
            inline .integer, .bool => |_, tag| @field(self, @tagName(tag)) = @field(value, @tagName(tag)),
        }
    }

    // TODO: consider arena allocator
    pub const AnyArray = union(AnyPrimitive.Type) {
        integer: []i64,
        float: []f32,
        bool: []bool,
        string: []std.ArrayList(u8),
        array: []AnyArray,

        pub fn deinit(self: AnyArray, gpa: std.mem.Allocator) void {
            switch (self) {
                .string => |strings| for (strings) |str| {
                    var str_mut = str;
                    str_mut.deinit(gpa);
                },
                .array => |arrays| for (arrays) |a| a.deinit(gpa),
                else => {},
            }

            switch (self) {
                inline else => |v| gpa.free(v),
            }
        }

        pub fn eql(self: AnyArray, other: AnyArray) bool {
            return switch (self) {
                .array => |arr| for (arr, other.array) |a, b| {
                    if (!a.eql(b)) break false;
                } else true,
                .string => false, // dont bother comparing lists of strings
                inline else => |v, tag| std.mem.eql(@typeInfo(@FieldType(AnyArray, @tagName(tag))).pointer.child, v, @field(other, @tagName(tag))),
            };
        }

        pub fn fromBlueprint(gpa: std.mem.Allocator, bp: AnyArray.Blueprint) !AnyArray {
            return switch (bp) {
                .integer => |default| integer: {
                    const out = try gpa.alloc(i64, default.len);
                    for (default, out) |d, *o| o.* = d.value;
                    break :integer .{ .integer = out };
                },
                .string => |default| string: {
                    const out = try gpa.alloc(std.ArrayList(u8), default.len);
                    for (default, out) |d, *o| o.* = .fromOwnedSlice(try gpa.dupe(u8, d.value));
                    break :string .{ .string = out };
                },
                // array of arrays
                // default = .{ .array = &.{ .{ .float = &.{ 0, 0, 0 } }, .{ .float = &.{ 0, 0, 0 } } } }
                .array => |default| array: {
                    const out = try gpa.alloc(AnyArray, default.len);
                    for (default, out) |d, *o| o.* = try .fromBlueprint(gpa, d);
                    break :array .{ .array = out };
                },
                inline else => |default, tag| @unionInit(AnyArray, @tagName(tag), try gpa.dupe(@typeInfo(@TypeOf(default)).pointer.child, default)),
            };
        }

        pub fn fromJson(gpa: std.mem.Allocator, tag: Type, json_array: std.json.Array) !AnyArray {
            if (json_array.items.len == 0) {
                std.debug.panic("We should have skipped printing any empty arrays", .{});
            }

            switch (tag) {
                .string => {
                    const slice = try gpa.alloc(std.ArrayList(u8), json_array.items.len);
                    for (slice, json_array.items) |*s, ja| {
                        s.* = .empty;
                        try s.appendSlice(gpa, ja.string);
                    }
                    return .{ .string = slice };
                },
                .array => {
                    const slice = try gpa.alloc(AnyArray, json_array.items.len);
                    for (slice, json_array.items) |*s, ja| s.* = try .fromJson(gpa, tag, ja.array);
                    return .{ .array = slice };
                },
                .float => {
                    const slice = try gpa.alloc(f32, json_array.items.len);
                    for (slice, json_array.items) |*s, ja| s.* = switch (ja) {
                        .float => |f| @floatCast(f),
                        .integer => |i| @floatFromInt(i),
                        else => @panic("expected float"),
                    };
                    return .{ .float = slice };
                },
                inline .bool, .integer => |inner_tag| {
                    const slice = try gpa.alloc(@TypeOf(@field(json_array.items[0], @tagName(inner_tag))), json_array.items.len);
                    for (slice, json_array.items) |*s, ja| s.* = @field(ja, @tagName(inner_tag));
                    return @unionInit(AnyArray, @tagName(inner_tag), slice);
                },
            }
        }

        pub fn wrapElement(self: AnyArray, comptime tag: Type, index: usize) AnyPrimitive {
            return @unionInit(AnyPrimitive, @tagName(tag), @field(self, @tagName(tag))[index]);
        }

        pub fn stringifyCustom(self: AnyArray, stringify: *std.json.Stringify) !void {
            switch (self) {
                .string => |strs| {
                    try stringify.beginArray();
                    for (strs) |str| try stringify.write(str.items);
                    try stringify.endArray();
                },
                .array => |arrays| {
                    try stringify.beginArray();
                    for (arrays) |array| try array.stringifyCustom(stringify);
                    try stringify.endArray();
                },
                inline else => |v| try stringify.write(v),
            }
        }

        pub fn len(self: AnyArray) usize {
            return switch (self) {
                inline else => |s| s.len,
            };
        }

        pub const Blueprint = union(AnyPrimitive.Type) {
            integer: []const AnyPrimitive.Blueprint.SignedInt,
            float: []const f32,
            bool: []const bool,
            string: []const AnyPrimitive.Blueprint.String,
            array: []const AnyArray.Blueprint,

            pub fn wrapElement(self: AnyArray.Blueprint, comptime tag: Type, index: usize) AnyPrimitive.Blueprint {
                return @unionInit(AnyPrimitive.Blueprint, @tagName(tag), @field(self, @tagName(tag))[index]);
            }
        };
    };

    pub const Blueprint = union(Type) {
        integer: SignedInt,
        float: f32,
        bool: bool,
        string: String,
        // normal string input + filepicker button
        // TODO: path: String,
        array: AnyArray.Blueprint,

        const SignedInt = struct {
            value: i64,
            min: ?i64 = null,
            max: ?i64 = null,

            pub fn fullRange(value: i64) SignedInt {
                return .{ .value = value };
            }
        };

        const String = struct {
            value: [:0]const u8,
            multiline: bool = false,

            pub fn init(value: [:0]const u8) String {
                return .{ .value = value };
            }

            pub fn initMulti(value: [:0]const u8) String {
                return .{ .value = value, .multiline = true };
            }
        };
    };
};
