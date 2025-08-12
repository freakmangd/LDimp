const std = @import("std");
const zgui = @import("zgui");
const c = @cImport({
    @cDefine("SDL_DISABLE_OLD_NAMES", {});
    @cInclude("SDL3/SDL.h");
    @cInclude("SDL3/SDL_revision.h");
    @cDefine("SDL_MAIN_HANDLED", {}); // We are providing our own entry point
    @cInclude("SDL3/SDL_main.h");
});

const AppState = struct {
    debug_allocator: std.heap.DebugAllocator(.{}),
    window: *c.SDL_Window,
    renderer: *c.SDL_Renderer,
    viewport_cam: c.SDL_Rect,

    pub fn allocator(self: *AppState) std.mem.Allocator {
        return self.debug_allocator.allocator();
    }
};

fn init(appstate_ptr: *?*anyopaque, _: [][*:0]u8) !c.SDL_AppResult {
    var dba: std.heap.DebugAllocator(.{}) = .{};
    errdefer _ = dba.deinit();

    const appstate = try dba.allocator().create(AppState);
    errdefer dba.allocator().destroy(appstate);

    appstate.* = .{
        .debug_allocator = dba,
        .window = undefined,
        .renderer = undefined,
        .viewport_cam = .{},
    };
    appstate_ptr.* = appstate;

    try errify(c.SDL_SetAppMetadata("LDimp", "0.0.0", "application.freakmangd.LDimp"));
    try errify(c.SDL_Init(c.SDL_INIT_VIDEO | c.SDL_INIT_AUDIO | c.SDL_INIT_GAMEPAD));

    try errify(c.SDL_CreateWindowAndRenderer("LDimp", 800, 600, 0, @ptrCast(&appstate.window), @ptrCast(&appstate.renderer)));
    errdefer c.SDL_DestroyWindow(appstate.window);
    errdefer c.SDL_DestroyRenderer(appstate.renderer);

    zgui.init(appstate.debug_allocator.allocator());
    _ = zgui.io.addFontFromFile("assets/VictorMono-Regular.ttf", 16.0);
    _ = zgui.io.getFontsTextDataAsRgba32();
    zgui.backend.init(appstate.window, appstate.renderer);

    std.debug.print("window pointer :: {*}\n", .{appstate.window});

    return c.SDL_APP_CONTINUE;
}

fn iterate(appstate: *AppState) !c.SDL_AppResult {
    zgui.backend.newFrame(800, 600);

    _ = zgui.begin("ajfiaowf", .{});
    zgui.text("lol.", .{});
    zgui.end();

    try errify(c.SDL_RenderClear(appstate.renderer));
    zgui.backend.draw(appstate.renderer);
    try errify(c.SDL_RenderPresent(appstate.renderer));

    return c.SDL_APP_CONTINUE;
}

fn onEvent(appstate: *AppState, event: *c.SDL_Event) !c.SDL_AppResult {
    _ = appstate;
    _ = zgui.backend.processEvent(event);

    if (event.type == c.SDL_EVENT_QUIT) {
        return c.SDL_APP_SUCCESS;
    }

    return c.SDL_APP_CONTINUE;
}

fn onQuit(appstate: *AppState, result: anyerror!c.SDL_AppResult) void {
    _ = appstate;
    _ = result catch |err| {
        std.log.err("SDL Error: {}", .{err});
    };

    zgui.deinit();
}

pub fn main() !u8 {
    app_err.reset();
    var empty_argv: [0:null]?[*:0]u8 = .{};
    const status: u8 = @truncate(@as(c_uint, @bitCast(c.SDL_RunApp(empty_argv.len, @ptrCast(&empty_argv), sdlMainC, null))));
    return app_err.load() orelse status;
}

fn sdlMainC(argc: c_int, argv: ?[*:null]?[*:0]u8) callconv(.c) c_int {
    return c.SDL_EnterAppMainCallbacks(argc, @ptrCast(argv), sdlAppInitC, sdlAppIterateC, sdlAppEventC, sdlAppQuitC);
}

fn sdlAppInitC(appstate: ?*?*anyopaque, argc: c_int, argv: ?[*:null]?[*:0]u8) callconv(.c) c.SDL_AppResult {
    return init(appstate.?, @ptrCast(argv.?[0..@intCast(argc)])) catch |err| app_err.store(err);
}

fn sdlAppIterateC(appstate: ?*anyopaque) callconv(.c) c.SDL_AppResult {
    return iterate(@ptrCast(@alignCast(appstate.?))) catch |err| app_err.store(err);
}

fn sdlAppEventC(appstate: ?*anyopaque, event: ?*c.SDL_Event) callconv(.c) c.SDL_AppResult {
    return onEvent(@ptrCast(@alignCast(appstate.?)), event.?) catch |err| app_err.store(err);
}

fn sdlAppQuitC(appstate: ?*anyopaque, result: c.SDL_AppResult) callconv(.c) void {
    onQuit(@ptrCast(@alignCast(appstate.?)), app_err.load() orelse result);
}

var app_err: ErrorStore = .{};

const ErrorStore = struct {
    const status_not_stored = 0;
    const status_storing = 1;
    const status_stored = 2;

    status: c.SDL_AtomicInt = .{},
    err: anyerror = undefined,
    trace_index: usize = undefined,
    trace_addrs: [32]usize = undefined,

    fn reset(es: *ErrorStore) void {
        _ = c.SDL_SetAtomicInt(&es.status, status_not_stored);
    }

    fn store(es: *ErrorStore, err: anyerror) c.SDL_AppResult {
        if (c.SDL_CompareAndSwapAtomicInt(&es.status, status_not_stored, status_storing)) {
            es.err = err;
            if (@errorReturnTrace()) |src_trace| {
                es.trace_index = src_trace.index;
                const len = @min(es.trace_addrs.len, src_trace.instruction_addresses.len);
                @memcpy(es.trace_addrs[0..len], src_trace.instruction_addresses[0..len]);
            }
            _ = c.SDL_SetAtomicInt(&es.status, status_stored);
        }
        return c.SDL_APP_FAILURE;
    }

    fn load(es: *ErrorStore) ?anyerror {
        if (c.SDL_GetAtomicInt(&es.status) != status_stored) return null;
        if (@errorReturnTrace()) |dst_trace| {
            dst_trace.index = es.trace_index;
            const len = @min(dst_trace.instruction_addresses.len, es.trace_addrs.len);
            @memcpy(dst_trace.instruction_addresses[0..len], es.trace_addrs[0..len]);
        }
        return es.err;
    }
};
inline fn errify(value: anytype) error{SdlError}!switch (@typeInfo(@TypeOf(value))) {
    .bool => void,
    .pointer, .optional => @TypeOf(value.?),
    .int => |info| switch (info.signedness) {
        .signed => @TypeOf(@max(0, value)),
        .unsigned => @TypeOf(value),
    },
    else => @compileError("unerrifiable type: " ++ @typeName(@TypeOf(value))),
} {
    return switch (@typeInfo(@TypeOf(value))) {
        .bool => if (!value) error.SdlError,
        .pointer, .optional => value orelse error.SdlError,
        .int => |info| switch (info.signedness) {
            .signed => if (value >= 0) @max(0, value) else error.SdlError,
            .unsigned => if (value != 0) value else error.SdlError,
        },
        else => comptime unreachable,
    };
}
