import 'package:buddy/services/models/mirror/resume_rules.dart';
import 'package:flutter_test/flutter_test.dart';

/// Whether a partially-downloaded file may be appended to.
///
/// This is the rule that makes switching mirrors mid-download safe. Every case
/// here corrupts a file of exactly the right length if decided wrongly, which
/// no size check would catch.
void main() {
  test('a 206 that continues where we stopped is appended to', () {
    expect(
      classifyResume(
        status: 206,
        contentRange: 'bytes 100-6192/6193',
        offset: 100,
        expectedTotal: 6193,
      ),
      ResumeOutcome.append,
    );
  });

  test('a 200 WITH a matching Content-Range is appended to', () {
    // ModelScope answers small non-LFS files (vocab.json, merges.txt,
    // dict.txt) this way. Demanding a strict 206 would restart every one.
    expect(
      classifyResume(
        status: 200,
        contentRange: 'bytes 100-6192/6193',
        offset: 100,
        expectedTotal: 6193,
      ),
      ResumeOutcome.append,
    );
  });

  test('a 200 with no Content-Range restarts', () {
    // The server ignored the Range header, so this is the whole file:
    // appending would duplicate the prefix.
    expect(
      classifyResume(
        status: 200,
        contentRange: null,
        offset: 100,
        expectedTotal: 6193,
      ),
      ResumeOutcome.restart,
    );
  });

  test('a range starting somewhere else restarts', () {
    expect(
      classifyResume(
        status: 206,
        contentRange: 'bytes 0-6192/6193',
        offset: 100,
        expectedTotal: 6193,
      ),
      ResumeOutcome.restart,
    );
  });

  test('a total that disagrees with the manifest restarts', () {
    // A mirror serving a different total is serving a different artifact,
    // whatever the filename says.
    expect(
      classifyResume(
        status: 206,
        contentRange: 'bytes 100-998/999',
        offset: 100,
        expectedTotal: 6193,
      ),
      ResumeOutcome.restart,
    );
  });

  test('an unknown total is accepted when the offset lines up', () {
    expect(
      classifyResume(
        status: 206,
        contentRange: 'bytes 100-6192/*',
        offset: 100,
        expectedTotal: 6193,
      ),
      ResumeOutcome.append,
    );
  });

  test('nothing on disk means there is nothing to resume', () {
    expect(
      classifyResume(
        status: 206,
        contentRange: 'bytes 0-6192/6193',
        offset: 0,
        expectedTotal: 6193,
      ),
      ResumeOutcome.restart,
    );
  });

  test('an error response restarts rather than appending', () {
    for (final status in [301, 403, 404, 416, 500, 503]) {
      expect(
        classifyResume(
          status: status,
          contentRange: 'bytes 100-6192/6193',
          offset: 100,
          expectedTotal: 6193,
        ),
        ResumeOutcome.restart,
        reason: 'HTTP $status must not be appended to',
      );
    }
  });

  test('a malformed Content-Range restarts', () {
    for (final header in [
      'bytes',
      'bytes 100/6193',
      'bytes abc-def/6193',
      'items 100-200/6193',
      '',
    ]) {
      expect(
        classifyResume(
          status: 206,
          contentRange: header,
          offset: 100,
          expectedTotal: 6193,
        ),
        ResumeOutcome.restart,
        reason: 'must not trust "$header"',
      );
    }
  });
}
