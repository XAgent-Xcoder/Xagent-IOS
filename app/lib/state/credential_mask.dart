/// 本地落盘前脱敏文本中的常见凭据（PEM 私钥、API Key、Bearer Token、GitHub Token、AWS Access Key ID）。
///
/// 替换结果不含引号或反斜杠，可直接作用于 JSON 编码后的字符串而保持 JSON 合法。
const String _maskedToken = '[已脱敏]';

final List<(RegExp, String)> _credentialPatterns = <(RegExp, String)>[
  // PEM 私钥块（含 PKCS#8 / RSA / EC / OPENSSH 等）
  (
    RegExp(r'-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----'),
    _maskedToken,
  ),
  // Anthropic API Key
  (RegExp(r'sk-ant-[A-Za-z0-9_-]{8,}'), _maskedToken),
  // 通用 sk- 密钥
  (RegExp(r'\bsk-[A-Za-z0-9]{20,}'), _maskedToken),
  // HTTP Bearer Token
  (RegExp(r'[Bb]earer\s+[A-Za-z0-9._~+/=-]{16,}'), 'Bearer $_maskedToken'),
  // GitHub Token（ghp_ / gho_ / ghu_ / ghs_ / ghr_）
  (RegExp(r'\bgh[pousr]_[A-Za-z0-9]{16,}'), _maskedToken),
  // AWS Access Key ID
  (RegExp(r'\bAKIA[A-Z0-9]{16}\b'), _maskedToken),
];

/// 将 [input] 中匹配到的常见凭据替换为占位符 `[已脱敏]`。
String maskCredentials(String input) {
  if (input.isEmpty) return input;
  var result = input;
  for (final (pattern, replacement) in _credentialPatterns) {
    result = result.replaceAll(pattern, replacement);
  }
  return result;
}
