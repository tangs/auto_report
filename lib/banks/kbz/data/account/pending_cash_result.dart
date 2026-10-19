import 'package:auto_report/network/proto/get_cash_list_response.dart';

class PendingCashResult {
  final GetCashListResponseDataList task;
  bool? isSuccess;
  String reason;

  PendingCashResult(this.task, {this.isSuccess, required this.reason});

  PendingCashResult.fromJson(Map<String, dynamic> json)
      : task = GetCashListResponseDataList.fromJson(
            Map<String, dynamic>.from(json['task'])),
        isSuccess = json['isSuccess'] as bool?,
        reason = json['reason'] as String? ?? '' {
    if ((task.withdrawalsId?.isEmpty ?? true) || task.cashAccount == null) {
      throw const FormatException('Cash journal is missing task identity');
    }
  }

  Map<String, dynamic> toJson() => {
        'task': task.toJson(),
        'isSuccess': isSuccess,
        'reason': reason,
      };
}
