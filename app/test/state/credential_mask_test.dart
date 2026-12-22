import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:xagent/state/credential_mask.dart';

void main() {
  group('maskCredentials', () {
    test('leaves empty and benign text untouched', () {
      expect(maskCredentials(''), '');
      const benign = '你好，这是一段普通日志：status=200, path=/v1/chat, note=task-done';
      expect(maskCredentials(benign), benign);
    });

    test('masks PEM private key blocks and preserves surrounding text', () {
      const pemRsa = 'prefix\n'
          '-----BEGIN RSA PRIVATE KEY-----\n'
          'MIIEowIBAAKCAQEAtestkeydata1234567890\n'
          '-----END RSA PRIVATE KEY-----\n'
          'middle\n'
          '-----BEGIN OPENSSH PRIVATE KEY-----\n'
          'b3BlbnNzaC1rZXktdjEAAAAABG5vbmU=\n'
          '-----END OPENSSH PRIVATE KEY-----\n'
          'suffix';

      expect(
        maskCredentials(pemRsa),
        'prefix\n[已脱敏]\nmiddle\n[已脱敏]\nsuffix',
      );

      const pemGeneric = '-----BEGIN PRIVATE KEY-----\nabc123\n-----END PRIVATE KEY-----';
      expect(maskCredentials(pemGeneric), '[已脱敏]');
    });

    test('masks Anthropic keys and ignores too-short prefixes', () {
      expect(
        maskCredentials('key=sk-ant-api03_test1234-ABCD'),
        'key=[已脱敏]',
      );
      expect(
        maskCredentials('exact8=sk-ant-12345678'),
        'exact8=[已脱敏]',
      );
      // 7 chars after sk-ant- should remain untouched.
      expect(
        maskCredentials('short=sk-ant-1234567'),
        'short=sk-ant-1234567',
      );
    });

    test('masks generic sk- keys and leaves short or non-boundary strings untouched', () {
      expect(
        maskCredentials('token sk-0123456789abcdefghij done'),
        'token [已脱敏] done',
      );
      // 19 chars after sk- is below the 20-char threshold.
      expect(
        maskCredentials('short sk-0123456789abcdefghi done'),
        'short sk-0123456789abcdefghi done',
      );
      // Short sk- label.
      expect(
        maskCredentials('label sk-test ok'),
        'label sk-test ok',
      );
      // Not at a word boundary.
      expect(
        maskCredentials('desk-0123456789abcdefghij'),
        'desk-0123456789abcdefghij',
      );
    });

    test('masks Bearer tokens (case-insensitive B) and leaves short ones untouched', () {
      expect(
        maskCredentials('Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjMifQ.sig_123-abc+/='),
        'Authorization: Bearer [已脱敏]',
      );
      expect(
        maskCredentials('authorization: bearer abcdefghijklmnop'),
        'authorization: Bearer [已脱敏]',
      );
      // 15 chars after Bearer is below the 16-char threshold.
      expect(
        maskCredentials('Authorization: Bearer abcdefghijklmno'),
        'Authorization: Bearer abcdefghijklmno',
      );
    });

    test('masks GitHub tokens for ghp/gho/ghu/ghs/ghr prefixes', () {
      for (final prefix in const ['ghp', 'gho', 'ghu', 'ghs', 'ghr']) {
        final token = '${prefix}_0123456789abcdef';
        expect(
          maskCredentials('gh=$token'),
          'gh=[已脱敏]',
          reason: 'should mask $prefix prefix',
        );
      }
      // Unsupported prefix or too short.
      expect(maskCredentials('gha_0123456789abcdef'), 'gha_0123456789abcdef');
      expect(maskCredentials('ghp_0123456789abcde'), 'ghp_0123456789abcde');
    });

    test('masks AWS access key IDs with exact length and boundaries', () {
      expect(
        maskCredentials('aws_access_key_id=AKIA0123456789ABCDEF'),
        'aws_access_key_id=[已脱敏]',
      );
      // Wrong length (15 or 17 chars after AKIA) or lowercase.
      expect(maskCredentials('AKIA0123456789ABCDE'), 'AKIA0123456789ABCDE');
      expect(maskCredentials('AKIA0123456789ABCDEFG'), 'AKIA0123456789ABCDEFG');
      expect(maskCredentials('AKIA0123456789abcdef'), 'AKIA0123456789abcdef');
    });

    test('preserves valid JSON when masking JSON-encoded strings containing all patterns', () {
      final payload = <String, Object?>{
        'pem': '-----BEGIN EC PRIVATE KEY-----\nMHcCAQEEIExampleKeyData123456\n-----END EC PRIVATE KEY-----',
        'anthropic': 'use sk-ant-api03_test9876543210',
        'generic': 'api_key: sk-0123456789abcdefghij1234',
        'bearer': 'Bearer token_0123456789.abcdef~+/=-',
        'github': 'ghp_0123456789abcdef0123',
        'aws': 'AKIA0123456789ABCDEF',
        'benign': 'normal text with sk-short and 中文内容',
        'nested': <String, Object?>{
          'list': <String>[
            'bearer 0123456789abcdef',
            'ghs_abcdef0123456789',
          ],
        },
      };

      final encoded = jsonEncode(payload);
      final masked = maskCredentials(encoded);

      final decoded = jsonDecode(masked) as Map<String, Object?>;
      expect(decoded['pem'], '[已脱敏]');
      expect(decoded['anthropic'], 'use [已脱敏]');
      expect(decoded['generic'], 'api_key: [已脱敏]');
      expect(decoded['bearer'], 'Bearer [已脱敏]');
      expect(decoded['github'], '[已脱敏]');
      expect(decoded['aws'], '[已脱敏]');
      expect(decoded['benign'], 'normal text with sk-short and 中文内容');

      final nested = decoded['nested']! as Map<String, Object?>;
      expect(nested['list'], <String>['Bearer [已脱敏]', '[已脱敏]']);

      // Ensure none of the original secret values remain in the serialized string.
      expect(masked, isNot(contains('MHcCAQEEIExampleKeyData123456')));
      expect(masked, isNot(contains('sk-ant-api03_test9876543210')));
      expect(masked, isNot(contains('sk-0123456789abcdefghij1234')));
      expect(masked, isNot(contains('token_0123456789.abcdef~+/=-')));
      expect(masked, isNot(contains('ghp_0123456789abcdef0123')));
      expect(masked, isNot(contains('AKIA0123456789ABCDEF')));
    });
  });
}
