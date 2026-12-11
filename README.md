# auto_report

A new Flutter project.

## Wave protocol metadata

Wave request headers and transaction-history WebView requests use version
2.7.1 (versionCode 1473), matching the local WavePay 2.7.1 APK. Static
comparison confirms the login, wallet-balance, beneficiary and transfer paths
exist in that APK. Captured native request logs confirm security-token retrieval
uses GET https://app.wavemoney.io/v3/wmt-mfs-otp/security-token without query
parameters; auth and transfer token retrieval now share this URI. Its response
contains responseMap.securityCounter as a string. Dart's payment submission
request was not captured by the native logger, so complete transfer protocol
compatibility remains unverified. Do not use real transfers as a compatibility test.

## KBZ Cash Transfers

App version 2.6.21+100 uses KBZ protocol 5.9.1. Recipient lookup, pre-checkout,
and payment use the same local-format phone number, including its leading zero.
The backend task and withdrawals_id are kept unchanged.

Confirmed bank failures increment Cash fail and send refund_notice type=3;
confirmed successes increment Cash succ and send type=2. Callback delivery is
tracked separately and cannot turn a failed transfer into a successful one.
Pending callbacks retry every 20 seconds without repeating payment. Existing
legacy empty 2xx acknowledgements remain supported; explicit business/HTTP
errors keep the callback pending. Other banks retain their existing behavior.

KBZ cash task identity, result, counters and recent successful IDs are saved
locally before requests and outcome callbacks. Interrupted or unconfirmed
payments pause new transfers and expose Review Result in the expanded account.
Verify the actual bank history before choosing success or failure; failure can
allow the backend to reissue payment. Receipt queries remain available. Do not
clear app data or reinstall while a payment outcome is unresolved.

Run flutter test --no-pub --concurrency=1 for offline regression tests. Bank
responses and backend HTTP are mocked; tests never make real transfers.

## Getting Started

This project is a starting point for a Flutter application.

A few resources to get you started if this is your first Flutter project:

- [Lab: Write your first Flutter app](https://docs.flutter.dev/get-started/codelab)
- [Cookbook: Useful Flutter samples](https://docs.flutter.dev/cookbook)

For help getting started with Flutter development, view the
[online documentation](https://docs.flutter.dev/), which offers tutorials,
samples, guidance on mobile development, and a full API reference.
