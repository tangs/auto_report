# Wave 设备操作（2.7.1）

当前界面只显示“退出登录”，需要二次确认。注销当前设备授权的复选框固定勾选，
确认后调用服务端，成功后清除本工具保存的 Wave 会话、PIN、验证码和 History 会话缓存，
关闭此账号的上报、转账及内部转账开关。账号记录保留，方便重新登录。
其他账号独立运行。失败提示服务端错误；超时或连接中断时暂停任务，提示结果未确认，
不自动重试，也不当作退出成功。

“授权其他设备”的代码保留，默认隐藏；手动测试时可用
`--dart-define=WAVE_DEVICE_AUTHORIZATION=true` 显示。
该流程只展示服务端返回的其他待授权设备，需要选择设备并输入 PIN。
确认前重新获取设备列表，授权成功后当前设备退出登录。旧账号需要重新登录一次，
以保存登录响应中的 `responseMap.agentId`。Test Cash 仍默认隐藏。

## APK 核对依据

参考同级目录 `apk_v2.7.1/WavePay_2.7.1`，未修改 APK。

| 操作 | 协议 |
| --- | --- |
| 获取设备 | `GET /v3/mfs-customer/registered-devices`，RSA `key` 请求头，AES 响应 |
| PIN 令牌 | `GET https://app.wavemoney.io/v3/wmt-mfs-otp/security-token` |
| 授权设备 | `PATCH /v3/mfs-customer/registered-devices`，表单 `data` 为 AES 加密 JSON |
| 注销当前设备 | `POST /v3/mfs-customer/self-deauthorize-device`，无查询参数及请求体 |

授权 JSON 字段为 `deviceAuthorizationStatus: "1"`、`deviceIdToPatch`、字符串 `agentId`、
`pin`。PIN 使用 APK 的 `wmpublic.pem` 对 `PIN:securityCounter` 做 RSA PKCS#1 加密，
该公钥与现有 `Config.rsaPublicKey1` 一致。设备状态 0 为待授权，1 为已授权，2 为已撤销。
请求和响应中的会话更新保存在对应账号，不记录 PIN、会话或完整加解密报文。

APK 中 `LogoutConfirmBottomSheet.setupView$lambda$0` 按复选框分支：
勾选走 `selfDeauthorize(true, true)`，取消勾选走 `deleteLocalData(false, true)`。
`selfDeauthorize` 经 `SelfDeauthorizeUseCase` 调用上述 POST，然后删除本地数据；
勾选项没有作为请求参数传递。生物识别数据的清理属于 APK 本地 Keystore 操作，
本工具没有对应的手机 Keystore。下次登录是否需要身份验证取决于服务端状态。

主要参考类：`EncryptedOWODApi`、`OneWalletOneDeviceAPI`、
`NetworkOneWalletOneDeviceService`、`DeAuthApproveUseCase`、
`PinSecurityRepoImpl`、`PinEncryptManagerImpl`、`RegisteredDevicesResponse`、
`LogoutConfirmBottomSheet`、`LogoutConfirmBottomSheetViewModel`。

## 验证

`flutter test test/wave_protocol_test.dart test/wave_test_cash_test.dart test/wave_device_actions_test.dart`

使用模拟 HTTP 服务，覆盖协议、加密表单、会话轮换、过期设备请求、重复操作保护、
账号隔离、退出确认和取消、固定勾选项、隐藏授权入口、失败和未知结果。
测试不会连接 Wave 服务，也不会授权或退出真实账号。
