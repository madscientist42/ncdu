// SPDX-FileCopyrightText: Yorhel <projects@yorhel.nl>
// SPDX-FileCopyrightText: 2025 Ivan Stepanov <ivanstepanov@gmail.com>
// SPDX-License-Identifier: MIT

const std = @import("std");
const main = @import("main.zig");
const model = @import("model.zig");
const ui = @import("ui.zig");
const trash = @import("trash.zig");
const browser = @import("browser.zig");
const util = @import("util.zig");
const c = @import("c.zig").c;

var parent: *model.Dir = undefined;
var entry: *model.Entry = undefined;
var next_sel: ?*model.Entry = undefined; // Which item to select if deletion succeeds
var state: enum { confirm, busy_delete, busy_trash, err } = .confirm;
var confirm: enum { delete, trash, no, always_trash, always_delete } = .no;
var error_option: enum { abort, ignore, all } = .abort;
var error_code: anyerror = undefined;

pub fn setup(p: *model.Dir, e: *model.Entry, n: ?*model.Entry) void {
    parent = p;
    entry = e;
    next_sel = n;
    switch (main.config.delete_action) {
        .ask => {
            state = .confirm;
            confirm = .no;
        },
        .always_delete => state = .busy_delete,
        .always_trash => state = .busy_trash,
    }
}


// Returns true to abort scanning.
fn err(e: anyerror) bool {
    if (main.config.ignore_delete_errors)
        return false;
    error_code = e;
    state = .err;

    while (main.state == .delete and state == .err)
        main.handleEvent(true, false);

    return main.state != .delete;
}

fn trashItem(path: *std.ArrayList(u8), ptr: *align(1) ?*model.Entry) bool {
    entry = ptr.*.?;
    main.handleEvent(false, false);
    if (main.state != .delete)
        return true;

    const original_len = path.items.len;
    defer path.shrinkRetainingCapacity(original_len);

    path.appendSlice(entry.name()) catch unreachable;

    // Only trash the top-level selected item, not recursively each file
    trash.trashFile(main.allocator, util.arrayListBufZ(path)) catch |e| return err(e);
    ptr.*.?.zeroStats(parent);
    ptr.* = ptr.*.?.next.ptr;
    return false;
}

fn deleteItem(dir: std.fs.Dir, path: [:0]const u8, ptr: *align(1) ?*model.Entry) bool {
    entry = ptr.*.?;
    main.handleEvent(false, false);
    if (main.state != .delete)
        return true;

    if (entry.dir()) |d| {
        var fd = dir.openDirZ(path, .{ .no_follow = true, .iterate = false }) catch |e| return err(e);
        var it = &d.sub.ptr;
        parent = d;
        defer parent = parent.parent.?;
        while (it.*) |n| {
            if (deleteItem(fd, n.name(), it)) {
                fd.close();
                return true;
            }
            if (it.* == n) // item deletion failed, make sure to still advance to next
                it = &n.next.ptr;
        }
        fd.close();
        dir.deleteDirZ(path) catch |e|
            return if (e != error.DirNotEmpty or d.sub.ptr == null) err(e) else false;
    } else
        dir.deleteFileZ(path) catch |e| return err(e);
    ptr.*.?.zeroStats(parent);
    ptr.* = ptr.*.?.next.ptr;
    return false;
}

// Returns the item that should be selected in the browser.
pub fn delete() ?*model.Entry {
    while (main.state == .delete and state == .confirm)
        main.handleEvent(true, false);
    if (main.state != .delete)
        return entry;

    // Find the pointer to this entry
    const e = entry;
    var it = &parent.sub.ptr;
    while (it.*) |n| : (it = &n.next.ptr)
        if (it.* == entry)
            break;

    // var path = std.ArrayList(u8).init(main.allocator);
    // defer path.deinit();
    // parent.fmtPath(true, &path);
    // if (path.items.len == 0 or path.items[path.items.len-1] != '/')
    //     path.append('/') catch unreachable;
    // path.appendSlice(entry.name()) catch unreachable;
    //
    // _ = deleteItem(std.fs.cwd(), util.arrayListBufZ(&path), it);

    switch (state) {
        .busy_trash => {
            var path = std.ArrayList(u8).init(main.allocator);
            defer path.deinit();
            parent.fmtPath(true, &path);
            // if (path.items.len > 0 and path.items[path.items.len - 1] != '/') {
            //     path.append('/') catch unreachable;
            // }
            if (path.items.len == 0 or path.items[path.items.len - 1] != '/') {
                path.append('/') catch unreachable;
            }
            _ = trashItem(&path, it);
        },
        .busy_delete => {
            var path = std.ArrayList(u8).init(main.allocator);
            defer path.deinit();
            path.appendSlice(entry.name()) catch unreachable;

            // if (path.items.len > 0 and path.items[path.items.len - 1] != '/') {
            //     path.append('/') catch unreachable;
            // }
            // if (path.items.len == 0 or path.items[path.items.len - 1] != '/') {
            //     path.append('/') catch unreachable;
            // }

            _ = deleteItem(std.fs.cwd(), util.arrayListBufZ(&path), it);
        },
        else => unreachable,
    }

    model.inodes.addAllStats();
    return if (it.* == e) e else next_sel;
}

fn drawConfirm() void {
    browser.draw();
    const box = ui.Box.create(6, 60, "Confirm delete");
    box.move(1, 2);
    ui.addstr("Are you sure you want to delete \"");
    ui.addstr(ui.shorten(ui.toUtf8(entry.name()), 21));
    ui.addch('"');
    if (entry.pack.etype != .dir)
        ui.addch('?')
    else {
        box.move(2, 17);
        ui.addstr("and all of its contents?");
    }

    box.move(4, 4);
    ui.style(if (confirm == .delete) .sel else .default);
    ui.addstr("delete");

    box.move(4, 13);
    ui.style(if (confirm == .trash) .sel else .default);
    ui.addstr("trash");

    box.move(4, 21);
    ui.style(if (confirm == .no) .sel else .default);
    ui.addstr("no");

    box.move(4, 26);
    ui.style(if (confirm == .always_trash) .sel else .default);
    ui.addstr("always trash");

    box.move(4, 41);
    ui.style(if (confirm == .always_delete) .sel else .default);
    ui.addstr("always delete");
}

fn drawProgress() void {
    var path = std.ArrayList(u8).init(main.allocator);
    defer path.deinit();

    // This is a bit of a hack, but parent is not set correctly during trashItem recursion
    // if (parent.sub.ptr == null) parent = entry.link().?.parent;

    parent.fmtPath(false, &path);
    path.append('/') catch unreachable;
    path.appendSlice(entry.name()) catch unreachable;

    // TODO: Item counts and progress bar would be nice.

    const title = switch (state) {
        .busy_trash => "Trashing...",
        .busy_delete => "Deleting...",
        else => unreachable,
    };
    const box = ui.Box.create(6, 60, title);
    box.move(2, 2);
    ui.addstr(ui.shorten(ui.toUtf8(util.arrayListBufZ(&path)), 56));
    box.move(4, 41);
    ui.addstr("Press ");
    ui.style(.key);
    ui.addch('q');
    ui.style(.default);
    ui.addstr(" to abort");
}

fn drawErr() void {
    var path = std.ArrayList(u8).init(main.allocator);
    defer path.deinit();
    parent.fmtPath(false, &path);
    path.append('/') catch unreachable;
    path.appendSlice(entry.name()) catch unreachable;

    const box = ui.Box.create(6, 60, "Error");
    box.move(1, 2);
    ui.addstr("Error deleting ");
    ui.addstr(ui.shorten(ui.toUtf8(util.arrayListBufZ(&path)), 41));
    box.move(2, 4);
    ui.addstr(ui.errorString(error_code));

    box.move(4, 14);
    ui.style(if (error_option == .abort) .sel else .default);
    ui.addstr("abort");

    box.move(4, 23);
    ui.style(if (error_option == .ignore) .sel else .default);
    ui.addstr("ignore");

    box.move(4, 33);
    ui.style(if (error_option == .all) .sel else .default);
    ui.addstr("ignore all");
}

pub fn draw() void {
    switch (state) {
        .confirm => drawConfirm(),
        .busy_delete, .busy_trash => drawProgress(),
        .err => drawErr(),
    }
}

pub fn keyInput(ch: i32) void {
    switch (state) {
        .confirm => switch (ch) {
            'h', c.KEY_LEFT => confirm = switch (confirm) {
                .delete => .always_delete,
                .trash => .delete,
                .no => .trash,
                .always_trash => .no,
                .always_delete => .always_trash,
            },
            'l', c.KEY_RIGHT => confirm = switch (confirm) {
                .delete => .trash,
                .trash => .no,
                .no => .always_trash,
                .always_trash => .always_delete,
                .always_delete => .delete,
            },
            'q' => main.state = .browse,
            '\n' => switch (confirm) {
                .delete => state = .busy_delete,
                .trash => state = .busy_trash,
                .no => main.state = .browse,
                .always_trash => {
                    main.config.delete_action = .always_trash;
                    state = .busy_trash;
                },
                .always_delete => {
                    main.config.delete_action = .always_delete;
                    state = .busy_delete;
                },
            },
            else => {},
        },
        .busy_delete, .busy_trash => {
            if (ch == 'q')
                main.state = .browse;
        },
        .err => switch (ch) {
            'h', c.KEY_LEFT => error_option = switch (error_option) {
                .all => .ignore,
                else => .abort,
            },
            'l', c.KEY_RIGHT => error_option = switch (error_option) {
                .abort => .ignore,
                else => .all,
            },
            'q' => main.state = .browse,
            '\n' => switch (error_option) {
                .abort => main.state = .browse,
                .ignore, .all => {
                    if (error_option == .all)
                        main.config.ignore_delete_errors = true;
                    state = switch (state) {
                        .busy_trash, .busy_delete => state,
                        else => unreachable,
                    };
                },
            },
            else => {},
        },
    }
}
