import 'dart:async';
import 'dart:convert';

import 'package:auto_report/banks/wave/config/config.dart';
import 'package:auto_report/banks/wave/utils/wave_crypto.dart';
import 'package:auto_report/rsa/rsa_helper.dart';
import 'package:http/http.dart' as http;

class WaveDeviceException implements Exception {
  final String message;
  final bool outcomeUnknown;
  const WaveDeviceException(this.message, {this.outcomeUnknown = false});
  @override
  String toString() => message;
}

class WaveRegisteredDevice {
  final String id;
  final String model;
  final String osVersion;
  final String lastModified;
  final int? status;

  WaveRegisteredDevice.fromJson(Map<String, dynamic> json)
      : id = json['deviceId']?.toString() ?? '',
        model = json['model']?.toString() ?? '未知设备',
        osVersion = json['osVersion']?.toString() ?? '',
        lastModified = json['lastModifiedDate']?.toString() ?? '',
        status = int.tryParse('${json['deviceAuthorizationStatus']}');
}

/// A fresh context is used for each encrypted request, as in EncryptedOWODApi.
class WaveDeviceCipher {
  final String uid;
  final String iv;
  WaveDeviceCipher({String? uid, String? iv})
      : uid = uid ?? WaveCrypto.generateRandomUid(),
        iv = iv ?? WaveCrypto.generateRandomIvB64();

  String get key {
    final result = WaveCrypto.encryptKeyHeader(uid, iv, Config.rsaPublicKey);
    if (result.startsWith('RSA加密失败')) {
      throw const WaveDeviceException('设备请求加密失败。');
    }
    return result;
  }

  String encrypt(String value) {
    final result = WaveCrypto.encryptRequest(value, uid, iv);
    if (result.startsWith('加密失败')) {
      throw const WaveDeviceException('设备请求加密失败。');
    }
    return result;
  }

  String decrypt(String value) => WaveCrypto.decryptResponse(value, uid, iv);
}

class WaveDeviceClient {
  final Map<String, String> Function() headers;
  final void Function(String) onSessionChanged;
  final String currentDeviceId;
  final WaveDeviceCipher Function() cipherFactory;
  final Duration timeout;

  WaveDeviceClient({
    required this.headers,
    required this.onSessionChanged,
    required this.currentDeviceId,
    WaveDeviceCipher Function()? cipherFactory,
    this.timeout = const Duration(seconds: Config.httpRequestTimeoutSeconds),
  }) : cipherFactory = cipherFactory ?? WaveDeviceCipher.new;

  Future<Map<String, dynamic>> _request(
    String method,
    Uri uri, {
    WaveDeviceCipher? cipher,
    Map<String, String>? form,
    bool mutating = false,
    bool allowEmpty = false,
  }) async {
    final client = http.Client();
    try {
      final request = http.Request(method, uri);
      request.headers.addAll(headers());
      request.headers['user-agent'] = 'okhttp/4.9.0';
      request.headers['accept'] = '*/*';
      if (cipher != null) request.headers['key'] = cipher.key;
      if (form != null) {
        // @Field(encoded=false): let http encode the encrypted data exactly once.
        request.bodyFields = form;
      } else if (cipher != null) {
        request.headers['content-type'] = 'text/plain';
      }
      final response = await (() async => http.Response.fromStream(
                await client.send(request),
              ))()
          .timeout(timeout);
      final session = response.headers[Config.wmtMfsKey];
      if (session != null && session.isNotEmpty) onSessionChanged(session);
      final ok = response.statusCode >= 200 && response.statusCode < 300;
      if (allowEmpty && ok && response.body.trim().isEmpty) return {};
      Map<String, dynamic> body;
      try {
        // Gateways sometimes return plaintext JSON errors for encrypted routes.
        final raw = response.body.trim();
        body = jsonDecode(cipher != null && !raw.startsWith('{')
            ? cipher.decrypt(raw)
            : raw) as Map<String, dynamic>;
      } catch (_) {
        throw WaveDeviceException(
          '无法解析服务端响应（HTTP ${response.statusCode}）。'
          '${mutating ? '操作结果未确认，请核对设备状态后再试。' : ''}',
          outcomeUnknown: mutating && ok,
        );
      }
      final code = body['statusCode']?.toString();
      final success = code == 'SC0000' || code == 'Success' || code == '0';
      if (!ok || (!success && !(allowEmpty && code == null && body.isEmpty))) {
        throw WaveDeviceException(
          '${body['message'] ?? '服务端拒绝请求'} '
          '（HTTP ${response.statusCode}, code=${code ?? '无'}）',
          outcomeUnknown: mutating && response.statusCode >= 500,
        );
      }
      return body;
    } on TimeoutException {
      throw WaveDeviceException(
        mutating ? '请求超时，操作结果未确认。已暂停账号任务，请核对设备状态后再试。' : '获取设备信息超时，请稍后重试。',
        outcomeUnknown: mutating,
      );
    } on http.ClientException {
      throw WaveDeviceException(
        mutating ? '网络连接中断，操作结果未确认。已暂停账号任务，请核对设备状态后再试。' : '网络连接失败，请检查网络后重试。',
        outcomeUnknown: mutating,
      );
    } finally {
      client.close();
    }
  }

  Future<List<WaveRegisteredDevice>> pendingDevices() async {
    final body = await _request(
        'GET', Uri.https(Config.host, 'v3/mfs-customer/registered-devices'),
        cipher: cipherFactory());
    final items = body['responseMap']?['registeredDevices'];
    if (items is! List) {
      throw const WaveDeviceException('服务端未返回有效的设备列表。');
    }
    return items
        .map((item) => WaveRegisteredDevice.fromJson(
            Map<String, dynamic>.from(item as Map)))
        .where((item) =>
            item.id.isNotEmpty &&
            item.id != currentDeviceId &&
            item.status == 0)
        .toList();
  }

  Future<void> authorize({
    required String deviceId,
    required int agentId,
    required String pin,
  }) async {
    if (!RegExp(r'^\d{4}$').hasMatch(pin)) {
      throw const WaveDeviceException('请输入 4 位数字 PIN。');
    }
    if (agentId <= 0) {
      throw const WaveDeviceException('缺少账号 agentId，请重新登录此账号。');
    }
    // Revalidate on confirmation: the selected request may have expired.
    final pending = await pendingDevices();
    if (!pending.any((device) => device.id == deviceId)) {
      throw const WaveDeviceException('该设备已不在待授权列表，请刷新后重试。');
    }
    final token = await _request('GET', Config.securityTokenUri);
    final counter = token['responseMap']?['securityCounter']?.toString();
    if (counter == null || counter.isEmpty) {
      throw const WaveDeviceException('服务端未返回 PIN 校验令牌。');
    }
    final cipher = cipherFactory();
    await _request(
        'PATCH', Uri.https(Config.host, 'v3/mfs-customer/registered-devices'),
        cipher: cipher,
        mutating: true,
        form: {
          'data': cipher.encrypt(jsonEncode({
            'deviceAuthorizationStatus': '1',
            'pin': RSAHelper.encrypt('$pin:$counter', Config.rsaPublicKey1),
            'deviceIdToPatch': deviceId,
            'agentId': '$agentId',
          })),
        });
  }

  Future<void> logout() async {
    // Official API returns Unit; a successful response can have an empty body.
    await _request('POST',
        Uri.https(Config.host, 'v3/mfs-customer/self-deauthorize-device'),
        mutating: true, allowEmpty: true);
  }
}
