import 'package:auto_report/network/proto/get_cash_list_response.dart';
import 'payment_verification.dart';

class PendingCashResult {
  final GetCashListResponseDataList task;
  bool? isSuccess;
  String reason;
  KbzPaymentVerification? verification;
  bool verificationPaused;

  PendingCashResult(this.task,
      {this.isSuccess,
      required this.reason,
      this.verification,
      this.verificationPaused = false});

  PendingCashResult.fromJson(Map<String, dynamic> json)
      : task = GetCashListResponseDataList.fromJson(
            Map<String, dynamic>.from(json['task'])),
        isSuccess = json['isSuccess'] as bool?,
        reason = json['reason'] as String? ?? '',
        verificationPaused = json['verificationPaused'] == true,
        verification = json['verification'] == null
            ? null
            : KbzPaymentVerification.fromJson(
                Map<String, dynamic>.from(json['verification'])) {
    if ((task.withdrawalsId?.isEmpty ?? true) || task.cashAccount == null) {
      throw const FormatException('Cash journal is missing task identity');
    }
  }

  Map<String, dynamic> toJson() => {
        'task': task.toJson(),
        'isSuccess': isSuccess,
        'reason': reason,
        'verification': verification?.toJson(),
        'verificationPaused': verificationPaused,
      };
}
