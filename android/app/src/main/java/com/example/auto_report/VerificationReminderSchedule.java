package com.example.auto_report;

/** Pure timing policy shared by fresh starts and foreground-service recovery. */
public final class VerificationReminderSchedule {
    public final long ringForMs;
    public final long nextTickMs;

    private VerificationReminderSchedule(long ringForMs, long nextTickMs) {
        this.ringForMs = ringForMs;
        this.nextTickMs = nextTickMs;
    }

    public static VerificationReminderSchedule at(long startedAtMs, long nowMs) {
        long elapsed = Math.max(0L, nowMs - startedAtMs);
        if (elapsed < 150_000L) {
            long remaining = 150_000L - elapsed;
            return new VerificationReminderSchedule(remaining, remaining);
        }
        long afterInitial = elapsed - 150_000L;
        long offset = afterInitial % 60_000L;
        long active = afterInitial >= 60_000L && offset < 5_000L ? 5_000L - offset : 0L;
        return new VerificationReminderSchedule(active, active > 0L ? active : 60_000L - offset);
    }
}
