//! A program and the processes it starts, to be killed together: a job
//! object on Windows, a process group elsewhere. The program is spawned with
//! `spawn_options` (suspended on Windows, so that it is in the job before it
//! can start anything), then `adopt`ed.

const std = @import("std");
const builtin = @import("builtin");

const is_windows = builtin.target.os.tag == .windows;

/// The job object (Windows; null when the process could not be put in one),
/// or the process group, whose id is the program's pid
id: if (is_windows) ?std.os.windows.HANDLE else std.posix.pid_t,

const Group = @This();

/// What `std.process.spawn` needs for `adopt`: its own process group, whose
/// id is its pid (not Windows), and started suspended (Windows)
pub const spawn_options: struct { pgid: ?std.posix.pid_t, start_suspended: bool } = .{
    .pgid = if (is_windows) null else 0,
    .start_suspended = is_windows,
};

/// Puts the program, spawned with `spawn_options`, in a group, and lets it
/// run
pub fn adopt(child: *const std.process.Child) Group {
    if (!is_windows) return .{ .id = child.id.? };
    const job = win.CreateJobObjectW(null, null);
    if (job) |j| {
        var info = std.mem.zeroes(win.JOBOBJECT_EXTENDED_LIMIT_INFORMATION);
        info.BasicLimitInformation.LimitFlags = win.JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
        const ok = win.SetInformationJobObject(j, win.JobObjectExtendedLimitInformation, &info, @sizeOf(win.JOBOBJECT_EXTENDED_LIMIT_INFORMATION)) != 0 and
            win.AssignProcessToJobObject(j, child.id.?) != 0;
        if (!ok) {
            std.os.windows.CloseHandle(j);
            _ = win.ResumeThread(child.thread_handle);
            return .{ .id = null };
        }
    }
    _ = win.ResumeThread(child.thread_handle);
    return .{ .id = job };
}

pub fn kill(g: Group) void {
    if (is_windows) {
        if (g.id) |j| _ = win.TerminateJobObject(j, 1);
    } else std.posix.kill(-g.id, .KILL) catch {};
}

/// Done with it: on Windows the processes still in the job end
pub fn close(g: Group) void {
    if (is_windows) if (g.id) |j| std.os.windows.CloseHandle(j);
}

const win = struct {
    const HANDLE = std.os.windows.HANDLE;

    const JOBOBJECT_BASIC_LIMIT_INFORMATION = extern struct {
        PerProcessUserTimeLimit: i64,
        PerJobUserTimeLimit: i64,
        LimitFlags: u32,
        MinimumWorkingSetSize: usize,
        MaximumWorkingSetSize: usize,
        ActiveProcessLimit: u32,
        Affinity: usize,
        PriorityClass: u32,
        SchedulingClass: u32,
    };
    const IO_COUNTERS = extern struct {
        ReadOperationCount: u64,
        WriteOperationCount: u64,
        OtherOperationCount: u64,
        ReadTransferCount: u64,
        WriteTransferCount: u64,
        OtherTransferCount: u64,
    };
    const JOBOBJECT_EXTENDED_LIMIT_INFORMATION = extern struct {
        BasicLimitInformation: JOBOBJECT_BASIC_LIMIT_INFORMATION,
        IoInfo: IO_COUNTERS,
        ProcessMemoryLimit: usize,
        JobMemoryLimit: usize,
        PeakProcessMemoryUsed: usize,
        PeakJobMemoryUsed: usize,
    };
    const JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE: u32 = 0x2000;
    const JobObjectExtendedLimitInformation: i32 = 9;

    extern "kernel32" fn CreateJobObjectW(attributes: ?*anyopaque, name: ?[*:0]const u16) callconv(.winapi) ?HANDLE;
    extern "kernel32" fn SetInformationJobObject(job: HANDLE, class: i32, info: *const anyopaque, len: u32) callconv(.winapi) i32;
    extern "kernel32" fn AssignProcessToJobObject(job: HANDLE, process: HANDLE) callconv(.winapi) i32;
    extern "kernel32" fn TerminateJobObject(job: HANDLE, code: u32) callconv(.winapi) i32;
    extern "kernel32" fn ResumeThread(thread: HANDLE) callconv(.winapi) u32;
};
