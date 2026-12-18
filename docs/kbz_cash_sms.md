# KBZPay 5.9.1 退款短信验证

退款付款响应返回 `needVerify=true`、`verifyType=MESSAGE` 和有效
`businessUniqueId` 时，将原退款任务保存为等待验证，关闭该账号自动退款及内部转账。
账号页面自动弹出对话框，显示付款手机号、收款手机号、金额、任务号及银行提示。
多个账号按顺序弹窗，验证信息和提交操作只属于当前账号。

用户输入 6 位验证码后发送 `RiskControlCheckVerifyMessage`，业务字段为
`businessUniqueId`、`initiatorMSISDN`、`verifyMessage`，使用 NEW 请求及现有签名、加密通道。
只有 `isCorrect=true` 且 `isFinish=true` 后才继续付款。
若银行继续要求 MESSAGE，可再次输入；若要求 NRC、PIN、二维码等其他验证，保留任务并显示要求、暂停处理。

进入对话框不自动发送短信，与原包一致。重发使用 `RiskControlSendVerifyMessage`，
不带验证码；重发倒计时按原包 `optExpiredSecond` 的默认值 180 秒处理，并在请求前持久化，
避免重发响应丢失后连续发送。

取消、返回或关闭页面会保留任务并暂停，不上报退款失败、不增加失败次数，之后可点击“继续验证”。
请求进行中禁止重复点击，提交完成后根据结果继续或显示错误。
应用重启后等待验证的任务保持暂停，需要手动继续。

## 继续原订单

保存 `prepayId`、`businessUniqueId`、原付款手机号/收款手机号/金额/备注及会话指纹。
验证完成后沿用原 `prepayId` 和付款字段，新增 `businessUniqueId`，
重新生成时间戳、请求流水号和匹配该流水号的 PIN 密文。
不会再次调用 PreCheckout 创建新订单。登录会话、手机号或退款信息变化时拒绝续付，
转为人工核对结果，避免旧验证上下文造成持续锁定。
新短信验证及续付请求的日志和验证任务不保存验证码、明文 PIN 或会话 token。

续付前先持久化“付款结果未知”状态，移除可自动继续的验证上下文。
续付超时、断网或应用被关闭后，不会自动重新付款，保留原有人工核对结果入口。
仅明确收到最终付款结果后才向上游回调；回调失败时只补回调，不重复验证或付款。
最终结果兼容旧 `TitleInfo.orderStatus` 和 5.9.1 收银台的 `TitleInfo.transStatus`，
冲突或缺少明确状态时保持未知，不把请求受理成功当作付款成功。

旧版本已经保存的未知结果只有任务及原因文本，缺少业务验证标识和原预支付标识，
无法直接补做短信验证，仍需先核对银行交易记录并处理旧任务。

## 协议依据与验证范围

依据本地 KBZPay 5.9.1 的 `RiskCheckSmsCodeActivity`、`RiskSmsRequest`、
`PreCheckOutFragment.riskVerifyResult`、`PreCheckOutViewModel.buildP2PPayOrderRequestParams`。
原包请求地址支持按命令动态路由；本工具沿用当前 KBZ 网关。
短信及最终续付的真实服务端响应仍需用本人账号人工测试确认。

回归命令：`flutter test`。
新增 `kbz_cash_sms_test.dart` 覆盖正确/错误/失效验证码、原订单复用、取消及重启恢复、
会话变化、重复提交、续付结果未知、回调失败、重发冷却、后续验证要求、多账号弹窗及错误展示。
测试使用模拟银行和后台，不发送真实短信，也不执行真实转账。
