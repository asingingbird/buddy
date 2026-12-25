import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;

/// A self-signed TLS certificate for 127.0.0.1 and localhost and its private
/// key, both PEM, made afresh at run time so the repository holds no key
/// material. No client trusts it unless told to, which is what a test of
/// certificate checking needs.
///
/// An RSA-2048 key signed with SHA-256 (sha256WithRSAEncryption), valid from a
/// day before [now] to a day after, built here in Dart (BigInt, DER) because
/// dart:io can load a certificate but not make one.
({String certificate, String privateKey}) selfSignedCertificate({
  DateTime? now,
}) {
  final random = Random.secure();
  final e = BigInt.from(65537);
  late BigInt p, q, n, d;
  do {
    p = _prime(1024, random);
    q = _prime(1024, random);
    n = p * q;
  } while (p == q ||
      n.bitLength != 2048 ||
      ((p - BigInt.one) * (q - BigInt.one)).gcd(e) != BigInt.one);
  d = e.modInverse((p - BigInt.one) * (q - BigInt.one));

  final at = (now ?? DateTime.now()).toUtc();
  final sha256WithRsa = _seq([
    _oid([1, 2, 840, 113549, 1, 1, 11]),
    _null,
  ]);
  final name = _seq([
    _set([
      _seq([
        _oid([2, 5, 4, 3]),
        _utf8('127.0.0.1'),
      ]),
    ]),
  ]);
  final tbs = _seq([
    _tagged(0xa0, _int(BigInt.two)), // v3
    _int(_positive(random, 16)),
    sha256WithRsa,
    name,
    _seq([
      _time(at.subtract(const Duration(days: 1))),
      _time(at.add(const Duration(days: 1))),
    ]),
    name,
    _seq([
      _seq([
        _oid([1, 2, 840, 113549, 1, 1, 1]),
        _null,
      ]),
      _bits(_seq([_int(n), _int(e)])),
    ]),
    _tagged(
      0xa3,
      _seq([
        // basicConstraints, critical: CA (it is its own issuer).
        _seq([
          _oid([2, 5, 29, 19]),
          _tlv(0x01, [0xff]),
          _octets(
            _seq([
              _tlv(0x01, [0xff]),
            ]),
          ),
        ]),
        // subjectAltName: IP 127.0.0.1 and DNS localhost.
        _seq([
          _oid([2, 5, 29, 17]),
          _octets(
            _seq([
              _tlv(0x87, [127, 0, 0, 1]),
              _tlv(0x82, ascii.encode('localhost')),
            ]),
          ),
        ]),
      ]),
    ),
  ]);
  final certificate = _seq([
    tbs,
    sha256WithRsa,
    _bits(_signPkcs1Sha256(tbs, d, n)),
  ]);

  final rsaKey = _seq([
    _int(BigInt.zero),
    _int(n),
    _int(e),
    _int(d),
    _int(p),
    _int(q),
    _int(d % (p - BigInt.one)),
    _int(d % (q - BigInt.one)),
    _int(q.modInverse(p)),
  ]);
  final privateKey = _seq([
    _int(BigInt.zero),
    _seq([
      _oid([1, 2, 840, 113549, 1, 1, 1]),
      _null,
    ]),
    _octets(rsaKey),
  ]);
  return (
    certificate: _pem('CERTIFICATE', certificate),
    privateKey: _pem('PRIVATE KEY', privateKey),
  );
}

// ---- RSA ------------------------------------------------------------------

final _smallPrimes = () {
  final sieve = List<bool>.filled(2000, true);
  final primes = <int>[];
  for (var i = 2; i < sieve.length; i++) {
    if (!sieve[i]) continue;
    primes.add(i);
    for (var j = i * i; j < sieve.length; j += i) {
      sieve[j] = false;
    }
  }
  return primes;
}();

BigInt _prime(int bits, Random random) {
  while (true) {
    // Odd, with the top two bits set, so the product of two is exactly
    // 2 * bits long.
    final candidate =
        _randomBits(bits, random) | (BigInt.from(3) << (bits - 2)) | BigInt.one;
    if (_smallPrimes.any(
      (prime) => candidate % BigInt.from(prime) == BigInt.zero,
    )) {
      continue;
    }
    if (_probablyPrime(candidate, random)) return candidate;
  }
}

/// Miller-Rabin with 40 random bases.
bool _probablyPrime(BigInt n, Random random) {
  final nMinusOne = n - BigInt.one;
  var d = nMinusOne;
  var r = 0;
  while (d.isEven) {
    d >>= 1;
    r++;
  }
  for (var round = 0; round < 40; round++) {
    final a =
        _randomBits(n.bitLength - 1, random) % (n - BigInt.from(3)) +
        BigInt.two;
    var x = a.modPow(d, n);
    if (x == BigInt.one || x == nMinusOne) continue;
    var composite = true;
    for (var i = 1; i < r; i++) {
      x = x.modPow(BigInt.two, n);
      if (x == nMinusOne) {
        composite = false;
        break;
      }
    }
    if (composite) return false;
  }
  return true;
}

BigInt _randomBits(int bits, Random random) {
  var value = BigInt.zero;
  for (var i = 0; i < bits; i += 32) {
    value = (value << 32) | BigInt.from(random.nextInt(1 << 32));
  }
  return value >> ((bits + 31) ~/ 32 * 32 - bits);
}

BigInt _positive(Random random, int bytes) =>
    _randomBits(bytes * 8 - 1, random) | BigInt.one;

/// EMSA-PKCS1-v1_5 with SHA-256 (RFC 8017 9.2), then m^d mod n.
List<int> _signPkcs1Sha256(List<int> message, BigInt d, BigInt n) {
  final digestInfo = _seq([
    _seq([
      _oid([2, 16, 840, 1, 101, 3, 4, 2, 1]),
      _null,
    ]),
    _octets(sha256.convert(message).bytes),
  ]);
  final k = (n.bitLength + 7) ~/ 8;
  final encoded = [
    0x00,
    0x01,
    ...List<int>.filled(k - digestInfo.length - 3, 0xff),
    0x00,
    ...digestInfo,
  ];
  final signature = _fromBytes(encoded).modPow(d, n);
  return _toBytes(signature, k);
}

BigInt _fromBytes(List<int> bytes) {
  var value = BigInt.zero;
  for (final byte in bytes) {
    value = (value << 8) | BigInt.from(byte);
  }
  return value;
}

List<int> _toBytes(BigInt value, int length) {
  final out = Uint8List(length);
  var rest = value;
  for (var i = length - 1; i >= 0; i--) {
    out[i] = (rest & BigInt.from(0xff)).toInt();
    rest >>= 8;
  }
  return out;
}

// ---- DER ------------------------------------------------------------------

List<int> _tlv(int tag, List<int> value) {
  final length = value.length;
  final List<int> encodedLength;
  if (length < 0x80) {
    encodedLength = [length];
  } else {
    final bytes = <int>[];
    for (var rest = length; rest > 0; rest >>= 8) {
      bytes.insert(0, rest & 0xff);
    }
    encodedLength = [0x80 | bytes.length, ...bytes];
  }
  return [tag, ...encodedLength, ...value];
}

List<int> _seq(List<List<int>> items) =>
    _tlv(0x30, [for (final item in items) ...item]);

List<int> _set(List<List<int>> items) =>
    _tlv(0x31, [for (final item in items) ...item]);

List<int> _tagged(int tag, List<int> content) => _tlv(tag, content);

const _null = [0x05, 0x00];

List<int> _int(BigInt value) {
  var bytes = value == BigInt.zero
      ? <int>[0]
      : _toBytes(value, (value.bitLength + 7) ~/ 8).toList();
  // Positive: a leading 0 when the top bit is set.
  if (bytes.first & 0x80 != 0) bytes = [0, ...bytes];
  return _tlv(0x02, bytes);
}

List<int> _oid(List<int> arcs) {
  final body = <int>[arcs[0] * 40 + arcs[1]];
  for (final arc in arcs.skip(2)) {
    final chunk = <int>[arc & 0x7f];
    for (var rest = arc >> 7; rest > 0; rest >>= 7) {
      chunk.insert(0, 0x80 | (rest & 0x7f));
    }
    body.addAll(chunk);
  }
  return _tlv(0x06, body);
}

List<int> _utf8(String text) => _tlv(0x0c, utf8.encode(text));

List<int> _octets(List<int> bytes) => _tlv(0x04, bytes);

List<int> _bits(List<int> bytes) => _tlv(0x03, [0, ...bytes]);

/// UTCTime, YYMMDDHHMMSSZ.
List<int> _time(DateTime at) {
  String two(int value) => value.toString().padLeft(2, '0');
  final text =
      '${two(at.year % 100)}${two(at.month)}${two(at.day)}'
      '${two(at.hour)}${two(at.minute)}${two(at.second)}Z';
  return _tlv(0x17, ascii.encode(text));
}

String _pem(String label, List<int> der) {
  final body = base64.encode(der);
  final lines = [
    for (var i = 0; i < body.length; i += 64)
      body.substring(i, min(i + 64, body.length)),
  ];
  return '-----BEGIN $label-----\n${lines.join('\n')}\n-----END $label-----\n';
}
