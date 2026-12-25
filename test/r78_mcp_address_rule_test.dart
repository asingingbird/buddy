import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:flutter_test/flutter_test.dart';

/// IMP-35 (seventeenth review): two of the secret-address rule's stated
/// exemptions had no test, and a punycode subdomain read as a token.
void main() {
  test('the registered name is never read as a token', () {
    // The rule reads only subdomain labels, not the name the owner
    // registered (here random-looking) or the top-level domain.
    expect(
      mcpAddressMayHoldSecret('https://k7x2m9q4w8e1r5t3.com/mcp'),
      isFalse,
    );
    expect(
      mcpAddressMayHoldSecret('https://k7x2m9q4w8e1r5t3.example.com/mcp'),
      isTrue,
    );
  });

  test("Discord's 17-19 digit ids are not tokens; 20 digits are", () {
    for (final id in [
      '12345678901234567',
      '123456789012345678',
      '1234567890123456789',
    ]) {
      expect(
        mcpAddressMayHoldSecret('https://example.com/discord/$id/mcp'),
        isFalse,
        reason: id,
      );
    }
    expect(
      mcpAddressMayHoldSecret(
        'https://example.com/discord/12345678901234567890/mcp',
      ),
      isTrue,
    );
  });

  test('a punycode subdomain reads as its Unicode form does', () {
    expect(mcpAddressMayHoldSecret('https://подписка.example.ru/mcp'), isFalse);
    for (final host in [
      'xn--80aaacgygy1ar5c.example.ru',
      'XN--80AACGYGY1AR5C.example.ru',
    ]) {
      expect(
        mcpAddressMayHoldSecret('https://$host/mcp'),
        isFalse,
        reason: host,
      );
    }
    // A token beside it still counts.
    expect(
      mcpAddressMayHoldSecret(
        'https://k7x2m9q4w8e1r5t3.xn--80aaacgygy1ar5c.example.ru/mcp',
      ),
      isTrue,
    );
  });
}
