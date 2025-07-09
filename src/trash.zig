// SPDX-FileCopyrightText: 2025 Ivan Stepanov <ivanstepanov@gmail.com>
// SPDX-License-Identifier: MIT

const std = @import("std");
const fs = std.fs;
const mem = std.mem;
const time = std.time;

/// Implements the FreeDesktop.org Trash specification for a single file or empty directory.
/// This function is not recursive; recursion should be handled by the caller.
pub fn trashFile(allocator: mem.Allocator, full_path: []const u8) !void {
    const cwd = fs.cwd();

    // 1. Determine the top-level trash directory path.
    const trash_dir_path = try getTrashDir(allocator);
    defer allocator.free(trash_dir_path);

    // 2. Ensure the trash subdirectories 'files' and 'info' exist.
    const trash_files_path = try fs.path.join(allocator, &.{ trash_dir_path, "files" });
    defer allocator.free(trash_files_path);
    const trash_info_path = try fs.path.join(allocator, &.{ trash_dir_path, "info" });
    defer allocator.free(trash_info_path);

    // Ensure the trash subdirectories exist using cwd relative operations
    cwd.makeDir(trash_files_path) catch |e| switch (e) {
        error.PathAlreadyExists => {},
        else => return e,
    };
    cwd.makeDir(trash_info_path) catch |e| switch (e) {
        error.PathAlreadyExists => {},
        else => return e,
    };

    // 3. Handle name collisions to find a unique name in the trash.
    const original_basename = fs.path.basename(full_path);
    var dest_basename_buf = std.ArrayList(u8).init(allocator);
    defer dest_basename_buf.deinit();

    var counter: u32 = 1;
    while (true) {
        try dest_basename_buf.writer().print("{s}", .{original_basename});

        const dest_file_path = try fs.path.join(allocator, &.{ trash_files_path, dest_basename_buf.items });
        defer allocator.free(dest_file_path);

        // Try to access the file - if it doesn't exist, we found our unique name
        cwd.access(dest_file_path, .{}) catch |err| {
            if (err == error.FileNotFound) {
                // This name is available
                break;
            }
            return err;
        };
        // File exists, try next name

        counter += 1;
        dest_basename_buf.clearRetainingCapacity();
        const ext = fs.path.extension(original_basename);
        const stem = fs.path.stem(original_basename);
        try dest_basename_buf.writer().print("{s}.{d}{s}", .{ stem, counter, ext });
    }
    const final_basename = try dest_basename_buf.toOwnedSlice();
    defer allocator.free(final_basename);

    // 4. Create and write the .trashinfo file.
    const info_file_name = try std.fmt.allocPrint(allocator, "{s}.trashinfo", .{final_basename});
    defer allocator.free(info_file_name);
    const info_file_path = try fs.path.join(allocator, &.{ trash_info_path, info_file_name });
    defer allocator.free(info_file_path);

    const info_file = try cwd.createFile(info_file_path, .{});
    defer info_file.close();

    const datetime = "2025-01-01T00:00:00"; // Simple placeholder for now

    // For simplicity, use the path as-is (proper URI encoding would be ideal)
    const uri_encoded_path = full_path;

    try info_file.writer().print(
        \\ [Trash Info]
        \\ Path=file://{s}
        \\ DeletionDate={s}
        \\
    , .{ uri_encoded_path, datetime });

    // 5. Finally, move the original file to the trash 'files' directory.
    const final_dest_path = try fs.path.join(allocator, &.{ trash_files_path, final_basename });
    defer allocator.free(final_dest_path);

    try cwd.rename(full_path, final_dest_path);
}

/// Finds the user's trash directory according to the XDG Base Directory Specification.
fn getTrashDir(allocator: mem.Allocator) ![]u8 {
    if (std.posix.getenv("XDG_DATA_HOME")) |xdg_data_home| {
        if (xdg_data_home.len > 0) {
            return fs.path.join(allocator, &.{ xdg_data_home, "Trash" });
        }
    }

    const home_dir = std.posix.getenv("HOME") orelse {
        return error.HomeDirectoryNotFound;
    };

    return fs.path.join(allocator, &.{ home_dir, ".local", "share", "Trash" });
}
