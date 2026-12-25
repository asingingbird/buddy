import 'dart:io';
import 'dart:typed_data';

/// The IPv4 address a host whose last label is a number writes, read as
/// the URL standard and the C library's resolver (`inet_aton`) read it:
/// one to four parts, each decimal, octal after a leading 0 or hex after
/// 0x, the last filling the bytes left. So `127.1`, `0177.0.0.1`,
/// `0x7f.0.0.1` and `2130706433` are all 127.0.0.1, and `192.168.001.001`
/// is 192.168.1.1. Null for a name or an IPv6 address. A host that ends
/// in a number but writes no address (`1.2.3.256`, `site.1`) throws a
/// [FormatException]: no top-level domain is a number, so it is no name
/// either (LLM-53).
InternetAddress? ipv4WrittenAsNumbers(String host) {
  var text = host.toLowerCase();
  if (text.contains(':')) return null;
  // A trailing dot ends a fully qualified name; the URL standard drops it.
  if (text.endsWith('.')) text = text.substring(0, text.length - 1);
  final parts = text.split('.');
  if (!_numberLabel.hasMatch(parts.last)) return null;
  if (parts.length > 4) {
    throw FormatException('More than four parts', host);
  }
  final values = [for (final part in parts) _addressPart(part, host)];
  final bytes = Uint8List(4);
  for (var i = 0; i < values.length - 1; i++) {
    if (values[i] > 0xff) throw FormatException('Part over 255', host);
    bytes[i] = values[i];
  }
  // The last part fills the bytes the others left.
  final left = 5 - values.length;
  final last = values.last;
  if (last >= 1 << (8 * left)) {
    throw FormatException('Last part too large', host);
  }
  for (var i = 0; i < left; i++) {
    bytes[3 - i] = (last >> (8 * i)) & 0xff;
  }
  return InternetAddress.fromRawAddress(bytes);
}

/// A label the URL standard reads as a number: decimal digits, or 0x and
/// hex digits.
final _numberLabel = RegExp(r'^(?:[0-9]+|0x[0-9a-f]*)$');

/// One part of an address written as numbers: hex after 0x (at least one
/// digit), octal after a leading 0, else decimal; at most 32 bits.
int _addressPart(String part, String host) {
  final (digits, radix, valid) = part.startsWith('0x')
      ? (part.substring(2), 16, _hexDigits)
      : part.length > 1 && part.startsWith('0')
      ? (part.substring(1), 8, _octalDigits)
      : (part, 10, _decimalDigits);
  if (!valid.hasMatch(digits)) {
    throw FormatException('Not a number', host);
  }
  final value = BigInt.parse(digits, radix: radix);
  if (value.bitLength > 32) throw FormatException('Over 32 bits', host);
  return value.toInt();
}

final _hexDigits = RegExp(r'^[0-9a-f]+$');
final _octalDigits = RegExp(r'^[0-7]+$');
final _decimalDigits = RegExp(r'^[0-9]+$');

/// Whether [host], a URL's host, is a local network address: a private
/// IPv4 address (10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16), a link-local
/// one (169.254.0.0/16, fe80::/10), an IPv6 unique-local one (fc00::/7) or
/// an IPv4 one of these written as IPv6 (`::ffff:192.168.1.10`), or a name
/// ending in `.local` (a device announcing itself on the network, mDNS).
///
/// An IPv4 address written in another form (`192.168.1`, `0xc0a8010a`)
/// counts as the address it writes, as the resolver reads it
/// ([ipv4WrittenAsNumbers]); a host that writes no address, or a name with
/// an empty label, is none. This device's own addresses (loopback) are not
/// local network addresses, nor is any other name: what it resolves to is
/// up to the network. Carrier-grade NAT (100.64.0.0/10) is the provider's
/// network, not the user's, so it is not one either.
bool isLocalNetworkHost(String host) {
  var text = host.toLowerCase();
  if (text.startsWith('[') && text.endsWith(']')) {
    text = text.substring(1, text.length - 1);
  }
  if (text.contains(':')) {
    // An IPv6 link-local address may name its interface (`fe80::1%25en0`).
    final zone = text.indexOf('%');
    final address = InternetAddress.tryParse(
      zone < 0 ? text : text.substring(0, zone),
    );
    return address != null && _isLocalNetworkAddress(address);
  }
  if (text.endsWith('.')) text = text.substring(0, text.length - 1);
  if (text.isEmpty || text.split('.').any((label) => label.isEmpty)) {
    return false;
  }
  final InternetAddress? numbers;
  try {
    numbers = ipv4WrittenAsNumbers(text);
  } on FormatException {
    return false;
  }
  if (numbers != null) return _isLocalNetworkAddress(numbers);
  return text.endsWith('.local');
}

bool _isLocalNetworkAddress(InternetAddress address) {
  final b = address.rawAddress;
  if (address.type == InternetAddressType.IPv4) {
    return b[0] == 10 ||
        (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
        (b[0] == 192 && b[1] == 168) ||
        (b[0] == 169 && b[1] == 254);
  }
  if ((b[0] & 0xfe) == 0xfc) return true;
  if (b[0] == 0xfe && (b[1] & 0xc0) == 0x80) return true;
  final mapped =
      b.sublist(0, 10).every((x) => x == 0) && b[10] == 0xff && b[11] == 0xff;
  return mapped &&
      _isLocalNetworkAddress(InternetAddress.fromRawAddress(b.sublist(12, 16)));
}
