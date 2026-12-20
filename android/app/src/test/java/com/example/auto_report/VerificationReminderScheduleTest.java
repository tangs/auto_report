package com.example.auto_report;

/** Standalone JVM regression: no Android runtime, devices, sound or vibration. */
public final class VerificationReminderScheduleTest {
    private static void check(long elapsed, long active, long next) {
        VerificationReminderSchedule phase = VerificationReminderSchedule.at(1_000_000L, 1_000_000L + elapsed);
        if (phase.ringForMs != active || phase.nextTickMs != next) {
            throw new AssertionError("At " + elapsed + ": active=" + phase.ringForMs + ", next=" + phase.nextTickMs);
        }
    }

    public static void main(String[] args) {
        check(-500L, 150_000L, 150_000L);
        check(0L, 150_000L, 150_000L);
        check(149_999L, 1L, 1L);
        check(150_000L, 0L, 60_000L);
        check(209_999L, 0L, 1L);
        check(210_000L, 5_000L, 5_000L);
        check(214_999L, 1L, 1L);
        check(215_000L, 0L, 55_000L);
        check(269_999L, 0L, 1L);
        check(270_000L, 5_000L, 5_000L);
        check(3_810_000L, 5_000L, 5_000L);
        System.out.println("Verification reminder schedule: 11 boundary checks passed.");
    }
}
