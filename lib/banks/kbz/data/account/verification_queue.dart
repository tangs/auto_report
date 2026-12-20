import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'account_data.dart';
import 'pending_cash_result.dart';
import 'payment_verification.dart';

class KbzVerificationQueueEntry {
  final String key;
  final AccountData account;
  final PendingCashResult pending;
  final KbzPaymentVerification verification;
  final DateTime arrivedAt;
  final int sequence;
  const KbzVerificationQueueEntry(this.key, this.account, this.pending,
      this.verification, this.arrivedAt, this.sequence);
}

/// One attention queue across all accounts, including temporarily paused tasks.
class KbzVerificationQueue extends ChangeNotifier {
  List<KbzVerificationQueueEntry> _entries = [];
  String _snapshot = '';
  int _sequence = 0;
  int _lastCycleMs = 0;

  List<KbzVerificationQueueEntry> get entries => List.unmodifiable(_entries);
  int get length => _entries.length;
  int get reminderCount => _entries
      .where((entry) => !entry.verification.reminderAcknowledged)
      .length;
  DateTime? get reminderStartedAt {
    final starts = _entries
        .where((entry) => !entry.verification.reminderAcknowledged)
        .map((entry) => entry.verification.reminderStartedAt)
        .whereType<DateTime>()
        .toList()
      ..sort();
    return starts.isEmpty ? null : starts.first;
  }

  void acknowledgeReminders() {
    for (final entry in _entries) {
      entry.account.updateCashVerificationReminder(acknowledge: true);
    }
    synchronize(_entries.map((entry) => entry.account).toList());
  }

  void synchronize(Iterable<AccountData> accounts) {
    final previous = {for (final entry in _entries) entry.key: entry};
    final seen = <String>{};
    final next = <KbzVerificationQueueEntry>[];
    for (final account in accounts) {
      final pending = account.pendingCashResult;
      final verification = pending?.verification;
      if (account.needRemove ||
          !account.cashNeedsVerification ||
          verification?.type != 'MESSAGE') {
        continue;
      }
      final key = jsonEncode([
        account.platformUrl,
        account.platformKey,
        account.phoneNumber,
        pending!.task.withdrawalsId,
        verification!.prepayId,
        verification.businessUniqueId
      ]);
      if (!seen.add(key)) continue;
      next.add(KbzVerificationQueueEntry(key, account, pending, verification,
          verification.createdAt, previous[key]?.sequence ?? _sequence++));
    }
    next.sort((a, b) {
      final result = a.arrivedAt.compareTo(b.arrivedAt);
      return result == 0 ? a.sequence.compareTo(b.sequence) : result;
    });
    // New arrivals join the current attention cycle; taking over the whole
    // queue lets the next new task start its own 150-second cycle.
    final unacknowledged = next
        .where((entry) => !entry.verification.reminderAcknowledged)
        .toList();
    final starts = unacknowledged
        .map((entry) => entry.verification.reminderStartedAt)
        .whereType<DateTime>()
        .toList()
      ..sort();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final startedAt = starts.isEmpty
        ? DateTime.fromMillisecondsSinceEpoch(
            nowMs > _lastCycleMs ? nowMs : _lastCycleMs + 1)
        : starts.first;
    if (unacknowledged.isNotEmpty) {
      _lastCycleMs = startedAt.millisecondsSinceEpoch;
    }
    for (final entry in unacknowledged) {
      entry.account.updateCashVerificationReminder(startedAt: startedAt);
    }
    final snapshot = jsonEncode(next.map((entry) {
      final pending = entry.pending;
      return [
        entry.key,
        identityHashCode(entry.account),
        pending.verificationPaused,
        entry.account.isCashVerificationBusy,
        pending.verification!.verified,
        pending.verification!.message,
        entry.verification.reminderAcknowledged,
        entry.verification.reminderStartedAt?.millisecondsSinceEpoch
      ];
    }).toList());
    _entries = next;
    if (snapshot != _snapshot) {
      _snapshot = snapshot;
      notifyListeners();
    }
  }
}
