package main

import (
	"bytes"
	"os"
	"strconv"
	"strings"
	"time"

	"golang.org/x/sys/unix"
)

// monotonic reads CLOCK_MONOTONIC in nanoseconds, the clock Ruby's
// Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond) reads, so the
// supervisor's window boundaries mean the same instant in every process.
func monotonic() uint64 {
	var ts unix.Timespec
	if err := unix.ClockGettime(unix.CLOCK_MONOTONIC, &ts); err != nil {
		panic(err)
	}
	return uint64(ts.Sec)*1e9 + uint64(ts.Nsec)
}

func sleepUntil(deadline uint64) {
	if now := monotonic(); deadline > now {
		time.Sleep(time.Duration(deadline - now))
	}
}

// processCPU reads CLOCK_PROCESS_CPUTIME_ID: CPU seconds of every thread of
// this process, as /proc/self/stat's user plus system time.
func processCPU() (float64, bool) {
	var ts unix.Timespec
	if err := unix.ClockGettime(unix.CLOCK_PROCESS_CPUTIME_ID, &ts); err != nil {
		return 0, false
	}
	return float64(ts.Sec) + float64(ts.Nsec)/1e9, true
}

// USER_HZ, the unit of /proc/<pid>/stat CPU times, is 100 on Linux.
const clockTicks = 100

// cpuTimes returns user and system seconds for every thread of this process
// from /proc/self/stat, or false where /proc is unavailable.
func cpuTimes() (float64, float64, bool) {
	data, err := os.ReadFile("/proc/self/stat")
	if err != nil {
		return 0, 0, false
	}
	// Fields after the parenthesised command name; utime and stime are the
	// 14th and 15th fields overall.
	end := bytes.LastIndexByte(data, ')')
	fields := strings.Fields(string(data[end+1:]))
	if len(fields) < 13 {
		return 0, 0, false
	}
	user, err1 := strconv.ParseFloat(fields[11], 64)
	system, err2 := strconv.ParseFloat(fields[12], 64)
	if err1 != nil || err2 != nil {
		return 0, 0, false
	}
	return user / clockTicks, system / clockTicks, true
}

// statusKB reads one kB field, such as VmRSS or VmHWM, from /proc/self/status.
func statusKB(field string) (uint64, bool) {
	data, err := os.ReadFile("/proc/self/status")
	if err != nil {
		return 0, false
	}
	for _, line := range strings.Split(string(data), "\n") {
		if value, ok := strings.CutPrefix(line, field+":"); ok {
			number, err := strconv.ParseUint(strings.TrimSuffix(strings.TrimSpace(value), " kB"), 10, 64)
			return number, err == nil
		}
	}
	return 0, false
}

func statusField(field string) string {
	data, err := os.ReadFile("/proc/self/status")
	if err != nil {
		return ""
	}
	for _, line := range strings.Split(string(data), "\n") {
		if value, ok := strings.CutPrefix(line, field+":"); ok {
			return strings.TrimSpace(value)
		}
	}
	return ""
}

// resetPeak resets VmHWM to the current RSS through clear_refs (Linux 4.0+).
func resetPeak() bool {
	return os.WriteFile("/proc/self/clear_refs", []byte("5"), 0) == nil
}

// openFiles counts this process's open descriptors, or is nil where /proc is
// unavailable. Linux 6.2 and later give the count as the directory's size;
// before that it is listed, without the descriptor the listing holds.
func openFiles() any {
	if info, err := os.Stat("/proc/self/fd"); err == nil && info.Size() > 0 {
		return int(info.Size())
	}
	entries, err := os.ReadDir("/proc/self/fd")
	if err != nil {
		return nil
	}
	return len(entries) - 1
}
