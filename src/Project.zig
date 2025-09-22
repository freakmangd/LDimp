const std = @import("std");
const AnyPrimitive = @import("any_primitive.zig").AnyPrimitive;

const Project = @This();
pub const Id = u64;

// using pointers rn because idk, maybe actually storing an index would be better than *const Blueprint everywhere
blueprints: std.StringArrayHashMapUnmanaged(*Scene.Entity.Component.Blueprint),
loaded_scene: ?Scene,

pub fn init(gpa: std.mem.Allocator) !Project {
    return .{
        .loaded_scene = null,
        .blueprints = try .init(gpa, &.{
            "Transform",
            "Model",
            "Dynamic",
        }, &.{
            try .dupe(gpa, .transform_bp),
            try .dupe(gpa, .model_bp),
            try .dupe(gpa, .dynamic_bp),
        }),
    };
}

pub fn deinit(self: *Project, gpa: std.mem.Allocator) void {
    if (self.loaded_scene) |*scene| scene.deinit(gpa);
    for (self.blueprints.values()) |bp| gpa.destroy(bp);
    self.blueprints.deinit(gpa);
}

pub fn componentBlueprint(self: *const Project, bp_type: Scene.Entity.Component.Blueprint.Type) ?*const Scene.Entity.Component.Blueprint {
    return switch (bp_type) {
        .custom => |c| self.blueprints.get(c),
        else => |t| self.blueprints.values()[@intFromEnum(t)],
    };
}

pub fn write(self: Project, writer: *std.Io.Writer, whitespace: @FieldType(std.json.Stringify.Options, "whitespace")) !void {
    try std.json.Stringify.value(self, .{ .whitespace = whitespace }, writer);
}

pub fn jsonStringify(self: Project, stringify: *std.json.Stringify) !void {
    try stringify.beginObject();

    try stringify.objectField("component_blueprints");
    try stringify.beginArray();

    // skip builtin blueprints
    for (self.blueprints.keys()[3..], self.blueprints.values()[3..]) |bp_name, bp_value| {
        try stringify.beginObject();

        try stringify.objectField("name");
        try stringify.write(bp_name);

        try stringify.objectField("properties");
        try stringify.beginArray();
        for (bp_value.properties) |prop| {
            try stringify.write(prop);
        }
        try stringify.endArray();

        try stringify.endObject();
    }

    try stringify.endArray();
    try stringify.endObject();
}

pub const Scene = struct {
    entities: std.ArrayList(Entity) = .empty,

    selected_entities: std.AutoArrayHashMapUnmanaged(usize, void) = .empty,
    selected_components: std.AutoArrayHashMapUnmanaged(*Entity.Component, void) = .empty,

    pub const Entity = struct {
        pub const Component = @import("Component.zig");

        var next_id: Id = 0;

        id: Id = 0,
        name: [:0]const u8,
        components: std.SegmentedList(Component, 0) = .{},

        pub fn deinit(self: *Entity, gpa: std.mem.Allocator) void {
            gpa.free(self.name);

            var comp_iter = self.components.iterator(0);
            while (comp_iter.next()) |comp| {
                for (comp.properties) |*prop| {
                    switch (prop.blueprint.default) {
                        .string => prop.value.string.deinit(gpa),
                        .array => prop.value.array.deinit(gpa),
                        else => {},
                    }
                }
                gpa.free(comp.properties);
            }
            self.components.deinit(gpa);
        }

        pub fn getComponentConst(self: *Entity, comp_type: Component.Blueprint.Type) ?*const Component {
            var iter = self.components.constIterator(0);

            return while (iter.next()) |comp| {
                if (comp_type.eql(comp.blueprint.type)) break comp;
            } else null;
        }
    };

    pub fn deinit(self: *Scene, gpa: std.mem.Allocator) void {
        for (self.entities.items) |*ent| ent.deinit(gpa);
        self.entities.deinit(gpa);

        self.selected_entities.deinit(gpa);
        self.selected_components.deinit(gpa);
    }

    pub fn read(gpa: std.mem.Allocator, reader: *std.Io.Reader, project: Project) !Scene {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();

        var json_reader: std.json.Reader = .init(gpa, reader);
        defer json_reader.deinit();

        const value: std.json.Value = try std.json.parseFromTokenSourceLeaky(std.json.Value, arena_state.allocator(), &json_reader, .{});

        var entities: std.ArrayList(Entity) = try .initCapacity(gpa, value.array.items.len);

        for (value.array.items) |entity_value| {
            var new_ent: Entity = .{
                .name = try gpa.dupeZ(u8, entity_value.object.get("name").?.string),
            };

            for (entity_value.object.get("components").?.array.items) |component_value| {
                const component_name = component_value.object.get("name").?.string;
                const bp = project.blueprints.get(component_name) orelse {
                    std.debug.panic("TODO: were missing blueprint {s}", .{component_name});
                };

                const properties = component_value.object.get("properties").?.object;

                var comp: Entity.Component = try .fromBlueprint(gpa, bp);
                _ = &comp;

                for (comp.properties) |*prop| {
                    if (prop.blueprint.default == .array and prop.value.array.len() == 0) continue;

                    try prop.value.setFromJson(gpa, prop.blueprint, properties.get(prop.blueprint.name) orelse
                        @panic("level property doesnt exist in blueprint"));
                }

                try new_ent.components.append(gpa, comp);
            }

            entities.appendAssumeCapacity(new_ent);
        }

        return .{
            .entities = entities,
        };
    }

    pub fn write(self: Scene, writer: *std.Io.Writer, whitespace: @FieldType(std.json.Stringify.Options, "whitespace")) !void {
        try std.json.Stringify.value(self, .{ .whitespace = whitespace }, writer);
    }

    pub fn jsonStringify(self: Scene, stringify: *std.json.Stringify) !void {
        try stringify.beginArray();

        for (self.entities.items) |ent| {
            try stringify.beginObject();

            try stringify.objectField("name");
            try stringify.write(ent.name);

            try stringify.objectField("components");
            try stringify.beginArray();

            var comp_iter = ent.components.constIterator(0);
            while (comp_iter.next()) |comp| {
                try stringify.beginObject();

                try stringify.objectField("name");
                try stringify.write(comp.blueprint.name());

                try stringify.objectField("properties");
                try stringify.beginObject();

                for (comp.properties) |prop| {
                    if (prop.blueprint.default == .array and prop.value.array.len() == 0) {
                        continue;
                    }

                    try stringify.objectField(prop.blueprint.name);
                    try prop.value.stringifyCustom(prop.blueprint.default, stringify);
                }

                try stringify.endObject();
                try stringify.endObject();
            }

            try stringify.endArray();
            try stringify.endObject();
        }

        try stringify.endArray();
    }

    test "Scene.write" {
        const gpa = std.testing.allocator;

        var scene: Scene = .{};
        defer scene.deinit(gpa);

        var ent: Entity = .{ .name = "EntityName" };
        try ent.components.append(gpa, try .fromBlueprint(gpa, &.model_bp));
        try ent.components.append(gpa, try .fromBlueprint(gpa, &.transform_bp));
        try ent.components.append(gpa, try .fromBlueprint(gpa, &.test_bp));

        ent.components.at(ent.components.len - 1).properties[7].value.array.bool[2] = true;

        try scene.entities.append(gpa, ent);

        var aw: std.Io.Writer.Allocating = .init(gpa);
        defer aw.deinit();

        try scene.write(&aw.writer, .indent_1);

        try std.testing.expectEqualStrings(
            \\[
            \\ {
            \\  "name": "EntityName",
            \\  "components": [
            \\   {
            \\    "name": "Model",
            \\    "properties": {
            \\     "path": ""
            \\    }
            \\   },
            \\   {
            \\    "name": "Transform",
            \\    "properties": {
            \\     "position": [
            \\      0,
            \\      0,
            \\      0
            \\     ],
            \\     "rotation": [
            \\      0,
            \\      0,
            \\      0
            \\     ],
            \\     "scale": [
            \\      1,
            \\      1,
            \\      1
            \\     ]
            \\    }
            \\   },
            \\   {
            \\    "name": "Test",
            \\    "properties": {
            \\     "SignedInt": 0,
            \\     "Float": 230.39999389648438,
            \\     "Bool": false,
            \\     "String": "",
            \\     "StringMultiline": "",
            \\     "SignedIntArray": [
            \\      0,
            \\      -1,
            \\      35
            \\     ],
            \\     "FloatArray": [
            \\      0,
            \\      1,
            \\      0
            \\     ],
            \\     "BoolArray": [
            \\      false,
            \\      true,
            \\      true
            \\     ],
            \\     "StringArray": [
            \\      "",
            \\      "",
            \\      ""
            \\     ]
            \\    }
            \\   }
            \\  ]
            \\ }
            \\]
        , aw.written());
    }
};

test "Project.write" {
    var project: Project = try .init(std.testing.allocator);
    defer project.deinit(std.testing.allocator);

    try project.blueprints.put(std.testing.allocator, "Test", &.test_bp);

    var aw: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer aw.deinit();

    try project.write(&aw.writer, .indent_1);

    try std.testing.expectEqualStrings(
        \\{
        \\ "component_blueprints": [
        \\  {
        \\   "name": "Test",
        \\   "properties": [
        \\    {
        \\     "name": "SignedInt",
        \\     "default": {
        \\      "integer": {
        \\       "value": 0,
        \\       "min": 0,
        \\       "max": 255
        \\      }
        \\     }
        \\    },
        \\    {
        \\     "name": "Float",
        \\     "default": {
        \\      "float": 230.39999389648438
        \\     }
        \\    },
        \\    {
        \\     "name": "Bool",
        \\     "default": {
        \\      "bool": false
        \\     }
        \\    },
        \\    {
        \\     "name": "String",
        \\     "default": {
        \\      "string": {
        \\       "value": "eh",
        \\       "multiline": false
        \\      }
        \\     }
        \\    },
        \\    {
        \\     "name": "StringMultiline",
        \\     "default": {
        \\      "string": {
        \\       "value": "",
        \\       "multiline": true
        \\      }
        \\     }
        \\    },
        \\    {
        \\     "name": "SignedIntArray",
        \\     "default": {
        \\      "array": {
        \\       "integer": [
        \\        {
        \\         "value": 0,
        \\         "min": null,
        \\         "max": null
        \\        },
        \\        {
        \\         "value": -1,
        \\         "min": null,
        \\         "max": null
        \\        },
        \\        {
        \\         "value": 35,
        \\         "min": null,
        \\         "max": null
        \\        }
        \\       ]
        \\      }
        \\     }
        \\    },
        \\    {
        \\     "name": "FloatArray",
        \\     "default": {
        \\      "array": {
        \\       "float": [
        \\        0,
        \\        1,
        \\        0
        \\       ]
        \\      }
        \\     }
        \\    },
        \\    {
        \\     "name": "BoolArray",
        \\     "default": {
        \\      "array": {
        \\       "bool": [
        \\        false,
        \\        true,
        \\        false
        \\       ]
        \\      }
        \\     }
        \\    },
        \\    {
        \\     "name": "StringArray",
        \\     "default": {
        \\      "array": {
        \\       "string": [
        \\        {
        \\         "value": "a",
        \\         "multiline": false
        \\        },
        \\        {
        \\         "value": "b",
        \\         "multiline": false
        \\        },
        \\        {
        \\         "value": "c",
        \\         "multiline": false
        \\        }
        \\       ]
        \\      }
        \\     }
        \\    }
        \\   ]
        \\  }
        \\ ]
        \\}
    , aw.written());
}
