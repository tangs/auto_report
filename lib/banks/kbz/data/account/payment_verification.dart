class KbzVerificationException implements Exception {
  final String message;
  const KbzVerificationException(this.message);
  @override
  String toString() => message;
}

/// The bank's original payment context. Never persist an OTP or PIN here.
class KbzPaymentVerification {
  final String prepayId;
  final String businessUniqueId;
  final String phone;
  final String recipient;
  final String amount;
  final String note;
  final String sessionTag;
  final DateTime createdAt;
  bool reminderAcknowledged;
  DateTime? reminderStartedAt;
  String type;
  String message;
  bool verified;
  DateTime resendAfter;

  KbzPaymentVerification({
    required this.prepayId,
    required this.businessUniqueId,
    required this.phone,
    required this.recipient,
    required this.amount,
    required this.note,
    required this.sessionTag,
    required this.type,
    required this.message,
    this.verified = false,
    DateTime? resendAfter,
    DateTime? createdAt,
    this.reminderAcknowledged = false,
    this.reminderStartedAt,
  })  : createdAt = createdAt ?? DateTime.now(),
        resendAfter =
            resendAfter ?? DateTime.now().add(const Duration(seconds: 180));

  factory KbzPaymentVerification.fromJson(Map<String, dynamic> json) {
    final result = KbzPaymentVerification(
      prepayId: json['prepayId'] as String,
      businessUniqueId: json['businessUniqueId'] as String,
      phone: json['phone'] as String,
      recipient: json['recipient'] as String,
      amount: json['amount'] as String,
      note: json['note'] as String,
      sessionTag: json['sessionTag'] as String,
      type: json['type'] as String,
      message: json['message'] as String,
      verified: json['verified'] == true,
      reminderAcknowledged: json['reminderAcknowledged'] == true,
      reminderStartedAt: json['reminderStartedAt'] is int
          ? DateTime.fromMillisecondsSinceEpoch(
              json['reminderStartedAt'] as int)
          : null,
      createdAt:
          DateTime.fromMillisecondsSinceEpoch(json['createdAt'] as int? ?? 0),
      resendAfter:
          DateTime.fromMillisecondsSinceEpoch(json['resendAfter'] as int),
    );
    if (result.prepayId.isEmpty ||
        result.businessUniqueId.isEmpty ||
        result.sessionTag.isEmpty) {
      throw const FormatException(
          'Incomplete KBZ payment verification context');
    }
    return result;
  }

  Map<String, dynamic> toJson() => {
        'prepayId': prepayId,
        'businessUniqueId': businessUniqueId,
        'phone': phone,
        'recipient': recipient,
        'amount': amount,
        'note': note,
        'sessionTag': sessionTag,
        'createdAt': createdAt.millisecondsSinceEpoch,
        'reminderAcknowledged': reminderAcknowledged,
        'reminderStartedAt': reminderStartedAt?.millisecondsSinceEpoch,
        'type': type,
        'message': message,
        'verified': verified,
        'resendAfter': resendAfter.millisecondsSinceEpoch,
      };
}

class KbzSmsCheckResult {
  final bool correct;
  final bool finished;
  final String nextType;
  final String message;
  const KbzSmsCheckResult(
      {required this.correct,
      required this.finished,
      required this.nextType,
      required this.message});
}
