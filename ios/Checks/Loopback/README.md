# iPhone 回环收信与问答检查

只用合成邮件与固定的测试输入。此目录的 Python 脚本在 `127.0.0.1:11993` 和 `127.0.0.1:18443` 提供临时 IMAP/TLS 和模型 HTTPS 服务。检索问答断言只发送用户选中的邮件；自动感知断言只发送感知日期内的邮件，并验证筛选导入日期、跨批补齐历史和自动落结果。为运行此用例，请在本机新建一台专用于测试的 iPhone 模拟器，不要在真机或日常调试的模拟器上添加下列测试根证书。

从项目根目录执行。把 `QA_SIM` 填为 `xcrun simctl list devices available` 给出的测试模拟器 ID：

```bash
QA_SIM='<专用模拟器 UDID>'
xcrun simctl boot "$QA_SIM"
mkdir -p .local/ios-fixture
chmod 700 .local/ios-fixture
openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 2 \
  -subj '/CN=ZhiXing QA localhost' \
  -addext 'subjectAltName=IP:127.0.0.1,DNS:localhost' \
  -addext 'extendedKeyUsage=serverAuth' \
  -keyout .local/ios-fixture/key.pem -out .local/ios-fixture/cert.pem
xcrun simctl bootstatus "$QA_SIM" -b
xcrun simctl keychain "$QA_SIM" add-root-cert "$PWD/.local/ios-fixture/cert.pem"
python3 ios/Checks/Loopback/servers.py --cert .local/ios-fixture/cert.pem --key .local/ios-fixture/key.pem
```

保持服务所在终端运行。在另一终端填写相同的 `QA_SIM` 后执行：

```bash
TEST_RUNNER_ZHIXING_LOOPBACK=1 xcodebuild test \
  -project ios/ZhiXing.xcodeproj -scheme ZhiXing \
  -destination "id=$QA_SIM" -parallel-testing-enabled NO \
  -only-testing:ZhiXingUITests/LocalWorkspaceTests/testSyntheticInboxAndGroundedAnswer \
  -only-testing:ZhiXingUITests/LocalWorkspaceTests/testDatedHistoryAndAutomaticPerception
```

用完停止 Python 服务。证书只为本次测试生成，留在 `.local/`。若不再需要该测试环境，可在 Simulator 中移除这台专用设备。模拟器成功表示应用、测试 IMAP 和测试模型的联动正常；不代表某个真实服务商已通过验收。
