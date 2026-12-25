/// Every lowercase Latin letter Unicode writes as one character and breaks
/// apart into a Latin base letter and accent marks (its canonical
/// decomposition, taken fully: NFD), from Python's unicodedata (Unicode
/// 13.0.0) over U+0000 to U+FFFF. Each record is the letter, then its parts,
/// the marks escaped: "ǚu\u0308\u030C" is ǚ, then u, a diaeresis and a caron.
/// Search reads each as its base letter (owner, 2026-12-01, XC-73.15 A).
const _records =
    'àa\u0300 áa\u0301 âa\u0302 ãa\u0303 äa\u0308 åa\u030A āa\u0304 '
    'ăa\u0306 ąa\u0328 ǎa\u030C ǟa\u0308\u0304 ǡa\u0307\u0304 '
    'ǻa\u030A\u0301 ȁa\u030F ȃa\u0311 ȧa\u0307 ḁa\u0325 ạa\u0323 ảa\u0309 '
    'ấa\u0302\u0301 ầa\u0302\u0300 ẩa\u0302\u0309 ẫa\u0302\u0303 '
    'ậa\u0323\u0302 ắa\u0306\u0301 ằa\u0306\u0300 ẳa\u0306\u0309 '
    'ẵa\u0306\u0303 ặa\u0323\u0306 '
    'ǣæ\u0304 ǽæ\u0301 '
    'ḃb\u0307 ḅb\u0323 ḇb\u0331 '
    'çc\u0327 ćc\u0301 ĉc\u0302 ċc\u0307 čc\u030C ḉc\u0327\u0301 '
    'ďd\u030C ḋd\u0307 ḍd\u0323 ḏd\u0331 ḑd\u0327 ḓd\u032D '
    'èe\u0300 ée\u0301 êe\u0302 ëe\u0308 ēe\u0304 ĕe\u0306 ėe\u0307 '
    'ęe\u0328 ěe\u030C ȅe\u030F ȇe\u0311 ȩe\u0327 ḕe\u0304\u0300 '
    'ḗe\u0304\u0301 ḙe\u032D ḛe\u0330 ḝe\u0327\u0306 ẹe\u0323 ẻe\u0309 '
    'ẽe\u0303 ếe\u0302\u0301 ềe\u0302\u0300 ểe\u0302\u0309 ễe\u0302\u0303 '
    'ệe\u0323\u0302 '
    'ḟf\u0307 '
    'ĝg\u0302 ğg\u0306 ġg\u0307 ģg\u0327 ǧg\u030C ǵg\u0301 ḡg\u0304 '
    'ĥh\u0302 ȟh\u030C ḣh\u0307 ḥh\u0323 ḧh\u0308 ḩh\u0327 ḫh\u032E '
    'ẖh\u0331 '
    'ìi\u0300 íi\u0301 îi\u0302 ïi\u0308 ĩi\u0303 īi\u0304 ĭi\u0306 '
    'įi\u0328 ǐi\u030C ȉi\u030F ȋi\u0311 ḭi\u0330 ḯi\u0308\u0301 ỉi\u0309 '
    'ịi\u0323 '
    'ĵj\u0302 ǰj\u030C '
    'ķk\u0327 ǩk\u030C ḱk\u0301 ḳk\u0323 ḵk\u0331 '
    'ĺl\u0301 ļl\u0327 ľl\u030C ḷl\u0323 ḹl\u0323\u0304 ḻl\u0331 ḽl\u032D '
    'ḿm\u0301 ṁm\u0307 ṃm\u0323 '
    'ñn\u0303 ńn\u0301 ņn\u0327 ňn\u030C ǹn\u0300 ṅn\u0307 ṇn\u0323 '
    'ṉn\u0331 ṋn\u032D '
    'òo\u0300 óo\u0301 ôo\u0302 õo\u0303 öo\u0308 ōo\u0304 ŏo\u0306 '
    'őo\u030B ơo\u031B ǒo\u030C ǫo\u0328 ǭo\u0328\u0304 ǿø\u0301 ȍo\u030F '
    'ȏo\u0311 ȫo\u0308\u0304 ȭo\u0303\u0304 ȯo\u0307 ȱo\u0307\u0304 '
    'ṍo\u0303\u0301 ṏo\u0303\u0308 ṑo\u0304\u0300 ṓo\u0304\u0301 ọo\u0323 '
    'ỏo\u0309 ốo\u0302\u0301 ồo\u0302\u0300 ổo\u0302\u0309 ỗo\u0302\u0303 '
    'ộo\u0323\u0302 ớo\u031B\u0301 ờo\u031B\u0300 ởo\u031B\u0309 '
    'ỡo\u031B\u0303 ợo\u031B\u0323 '
    'ṕp\u0301 ṗp\u0307 '
    'ŕr\u0301 ŗr\u0327 řr\u030C ȑr\u030F ȓr\u0311 ṙr\u0307 ṛr\u0323 '
    'ṝr\u0323\u0304 ṟr\u0331 '
    'śs\u0301 ŝs\u0302 şs\u0327 šs\u030C șs\u0326 ṡs\u0307 ṣs\u0323 '
    'ṥs\u0301\u0307 ṧs\u030C\u0307 ṩs\u0323\u0307 '
    'ţt\u0327 ťt\u030C țt\u0326 ṫt\u0307 ṭt\u0323 ṯt\u0331 ṱt\u032D '
    'ẗt\u0308 '
    'ùu\u0300 úu\u0301 ûu\u0302 üu\u0308 ũu\u0303 ūu\u0304 ŭu\u0306 '
    'ůu\u030A űu\u030B ųu\u0328 ưu\u031B ǔu\u030C ǖu\u0308\u0304 '
    'ǘu\u0308\u0301 ǚu\u0308\u030C ǜu\u0308\u0300 ȕu\u030F ȗu\u0311 '
    'ṳu\u0324 ṵu\u0330 ṷu\u032D ṹu\u0303\u0301 ṻu\u0304\u0308 ụu\u0323 '
    'ủu\u0309 ứu\u031B\u0301 ừu\u031B\u0300 ửu\u031B\u0309 ữu\u031B\u0303 '
    'ựu\u031B\u0323 '
    'ṽv\u0303 ṿv\u0323 '
    'ŵw\u0302 ẁw\u0300 ẃw\u0301 ẅw\u0308 ẇw\u0307 ẉw\u0323 ẘw\u030A '
    'ẋx\u0307 ẍx\u0308 '
    'ýy\u0301 ÿy\u0308 ŷy\u0302 ȳy\u0304 ẏy\u0307 ẙy\u030A ỳy\u0300 '
    'ỵy\u0323 ỷy\u0309 ỹy\u0303 '
    'źz\u0301 żz\u0307 žz\u030C ẑz\u0302 ẓz\u0323 ẕz\u0331 '
    'ẛſ\u0307 '
    'ǯʒ\u030C';

/// [_records] as (letter, its parts) pairs.
final latinLetterParts = [
  for (final record in _records.split(' ')) (record[0], record.substring(1)),
];
