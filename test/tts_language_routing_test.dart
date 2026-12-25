import 'package:buddy/features/call/call_voices.dart';
import 'package:buddy/services/speech/kokoro_languages.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/tts_script.dart';
import 'package:buddy/services/speech/tts_segmenter.dart';
import 'package:flutter_test/flutter_test.dart';

/// The backend and its frontend language are one decision.
///
/// Read-aloud correctly chose Kokoro for an English reply by dominant script,
/// then handed it the PERSISTED Chinese language preference. Kokoro v1.0 saw
/// `localeId=zh`, loaded Chinese number FSTs, and read every citation/date in
/// Mandarin inside otherwise-English speech.
void main() {
  for (final text in [
    'Sure!',
    'No problem.',
    'Perfect.',
    'Absolutely.',
    'I love you.',
  ]) {
    test('short ambiguous reply uses English: $text', () {
      expect(detectReadAloudTextLanguage(text), 'en');
    });
  }
  const fullReply = '''
The latest release of Dart is version 3.13, released on August 12, 2026
[1][2][3]. Key new features include primary constructors and improved tooling.
''';

  test('English content overrides a stale Chinese fallback', () {
    expect(detectReadAloudTextLanguage(fullReply, fallback: 'zh'), 'en');
  });

  test('Chinese content overrides an English fallback', () {
    expect(
      detectReadAloudTextLanguage('Dart 3.13 的发布日期是 2026 年 8 月 12 日。'),
      'zh',
    );
  });

  for (final fallback in ['hi', 'zh', 'ja']) {
    test('short Latin reply rejects $fallback script fallback', () {
      expect(
        detectReadAloudTextLanguage('Sure! Here it is.', fallback: fallback),
        'en',
      );
    });
  }

  // The Latin ones have a small word of their language ("en", "la", "com",
  // "os"): prose marked only by accented words names no language (REG-263
  // line 14, B; below).
  for (final (text, expected) in [
    ('Hola, ¿cómo estás? Me alegra mucho verte hoy en la ciudad.', 'es'),
    ('Bonjour tout le monde, je suis très heureuse de vous voir.', 'fr'),
    ('Ciao a tutti, oggi è una bellissima giornata.', 'it'),
    ('Olá, tudo bem? Hoje vamos conversar sobre música com os amigos.', 'pt'),
    ('यह एक सुंदर दिन है और मैं बहुत खुश हूँ।', 'hi'),
    ('今日はとても良い天気ですね。', 'ja'),
    ('日本語の文章を音声で読み上げる機能について説明します。', 'ja'),
    (
      '本日（**2026年7月27日**）の主なニュースをお届けします。\n\n'
          '### 国際・地政学\n'
          '米国がイラン空爆を一時停止、イラン側も同調を示唆。'
          '米軍は攻撃対象の減少を理由に空爆キャンペーンを一時停止しました。\n\n'
          '### ビジネス・テクノロジー\n'
          '大手半導体メーカーがAI企業と資金調達を巡り協議を行っています。',
      'ja',
    ),
  ]) {
    test('detects $expected so read-aloud can route it', () {
      expect(detectReadAloudTextLanguage(text), expected);
    });
  }

  test('Chinese is detected, so read-aloud can send it to a cloud voice', () {
    expect(detectReadAloudTextLanguage('今天是个好天气。'), 'zh');
  });

  // Restricted to a handful of candidates, the detector called German French
  // and Dutch or Vietnamese English, so Kokoro read them with English
  // pronunciation and no warning. Vietnamese with tone marks has no small word
  // Buddy knows, so only its accented words mark it and it names no language
  // (REG-263 line 14, B); the notice said "this language" for it already.
  for (final (text, expected) in [
    (
      'Guten Morgen! Heute ist das Wetter sehr schön und wir gehen in den Park.',
      'de',
    ),
    ('Goedemorgen! Vandaag is het mooi weer en we gaan naar het park.', 'nl'),
    (
      'Chào buổi sáng! Hôm nay thời tiết rất đẹp và chúng tôi đi công viên.',
      'und',
    ),
    ('안녕하세요. 오늘은 날씨가 정말 좋네요.', 'ko'),
    ('God morgon! Idag är vädret väldigt fint och vi går till parken.', 'sv'),
    ('Dzień dobry! Dzisiaj jest bardzo ładna pogoda i idziemy do parku.', 'pl'),
    ('Günaydın! Bugün hava çok güzel ve parka gidiyoruz.', 'tr'),
    (
      'Selamat pagi! Hari ini cuacanya sangat bagus dan kami pergi ke taman.',
      'id',
    ),
  ]) {
    test('detects $expected rather than reading it as English', () {
      expect(detectReadAloudTextLanguage(text), expected);
    });
  }

  test('Cyrillic text is never read as English', () {
    expect(
      detectReadAloudTextLanguage(
        'Доброе утро! Сегодня очень хорошая погода, и мы идём в парк.',
      ),
      isNot('en'),
    );
  });

  test('English naming foreign people and places stays English', () {
    expect(
      detectReadAloudTextLanguage(
        'Open GitHub, ask ChatGPT, then update Riverpod on your iPhone before '
        'the meeting with Jürgen and François in München.',
      ),
      'en',
    );
  });

  // Among 55 candidates, short English often scores just below Danish,
  // Norwegian, Swedish, Afrikaans or Turkish, and Kokoro refused to read it.
  // Code, tables and markup are not read aloud, so they must not decide either.
  test('short English replies are read as English', () {
    expect([
      for (final text in _shortEnglishReplies)
        if (detectReadAloudTextLanguage(text) != 'en') text,
    ], isEmpty);
  });

  // Each scores English close to its best guess, or shares short words with
  // English ("as", "no", "in", "is", "will"), or is made of words spelled the
  // same in English ("document", "public", "hospital"), so preferring English
  // must not take them.
  test('foreign replies close to English are not read as English', () {
    expect([
      for (final text in [
        'Oui, ça marche. Dis-moi si tu as besoin d’autre chose.',
        '¿Has visto mis llaves? No las encuentro.',
        'No, no me gusta nada. ¿Has probado el otro?',
        'Ich will nach Hause, es ist schon spät.',
        'Ich war in der Stadt, es ist so kalt heute.',
        'Ja, ik ben in de keuken. Wat is er aan de hand?',
        'Ik was in de winkel en had geen geld bij me.',
        'Tak, det lyder godt. Sig til, hvis du har brug for noget.',
        'Ja, det fungerer. Si fra hvis du trenger noe mer.',
        'Gratulerer med dagen! Jeg håper du får en fantastisk dag.',
        'Ja, dit werk. Laat my weet as jy nog iets nodig het.',
        'Ce document est important pour le client.',
        'Le transport public est important pour la ville.',
        'El director general del hospital central es un doctor popular.',
        'El plan social del gobierno regional es un error total.',
      ])
        if (detectReadAloudTextLanguage(text) == 'en') text,
    ], isEmpty);
  });

  // Words spelled the same in French, Spanish, Portuguese or Italian
  // ("service", "train", "public") and their inflections are English evidence
  // in text with no function word of those languages (REG-247 line 26).
  test('English signs made of words shared with Romance are English', () {
    expect([
      for (final text in [
        'Central Station\nTrain Departures\nTaxi Service',
        'Contact client services for a refund.',
        'Contact client service for a refund.',
        'Photo booth, culture festival, local food stalls.',
        'Trains leave hourly; services resume Monday.',
        'National Museum / Public Transport / Tourist Guides',
        'Global services update: transport tickets refunded.',
        'Excellent hotels close to popular concert venues.',
      ])
        if (detectReadAloudTextLanguage(text) != 'en') text,
    ], isEmpty);
  });

  // The same words with an article, a preposition or "and" of the language
  // count for neither side, so these stay foreign (REG-237 line 10).
  test('Romance lines made of words shared with English stay foreign', () {
    expect([
      for (final text in [
        'Um hotel central e um restaurante popular.',
        'Um plano social e um hospital central.',
        'Um doutor popular no hospital central.',
        'O hotel central tem um restaurante popular.',
        'Film e sport per tutti: radio, concert, festival.',
        'Hotel central, sport e film per turisti.',
        'Un hotel central, un restaurant populaire.',
        'Un document important, un client personnel.',
        'Train, transport public et hotel central.',
        'Un hotel central y un restaurante popular.',
        'Un doctor popular y un hospital central.',
      ])
        if (detectReadAloudTextLanguage(text) == 'en') text,
    ], isEmpty);
  });

  // Signs have no function words, so a word of the language with a letter
  // outside ASCII ("Hôtel", "Típic") keeps the shared words from counting as
  // English, and Kokoro shows its English-only notice instead of reading them
  // with English pronunciation (REG-249 line 7). English signs with an
  // accented name or loanword stay English.
  test('foreign signs made of words shared with English stay foreign', () {
    expect([
      for (final text in [
        'Hôtel Central\nRestaurant Traditionnel\nParking',
        'Hotel Central\nRestaurant Típic\nAparcament',
        'Hospital General\nUrgències\nConsultes Externes',
        'Hotel Central\nRestaurant Tradițional\nParcare',
        'Hotel Restaurant Central\nBucătărie Tradițională',
      ])
        if (detectReadAloudTextLanguage(text) == 'en') text,
    ], isEmpty);
    expect([
      for (final text in [
        'Café Central\nHotel Restaurant\nFree Parking',
        'Hotel Bristol Zürich\nRestaurant\nRoom Service',
        'Hotel Müller\nRestaurant\nConference Rooms',
        'Hotel Español\nRestaurant and Rooftop Bar\nFree Wi-Fi',
        'São Paulo General Hospital\nVisitor Information',
        'Our hotel restaurant serves crêpes and croissants.',
      ])
        if (detectReadAloudTextLanguage(text) != 'en') text,
    ], isEmpty);
  });

  // The marker took an accented loanword or name for a word of the language,
  // so English signs and menus with one lost the shared words and got the
  // English-only notice, and × read as a letter (REG-250 line 3). Loanwords
  // English writes with accents, possessives, names after a title and letters
  // no Romance language writes stay English; the foreign signs above stay
  // foreign.
  test('English signs with an accented loanword or name are English', () {
    expect([
      for (final text in [
        'Jalapeño Burgers\nRestaurant Specials\nTable Service',
        'Résumé Clinic\nCareer Services\nRoom 12',
        'Crème Brûlée\nRestaurant Desserts\nTable Service',
        'Château Hotel\nRestaurant\nWedding Venue',
        'Fiancé Visa Services\nDocument Checks\nAppointments',
        'Crêperie Restaurant\nTable Service\nGroup Bookings',
        'Noël Christmas Market\nPopular Gifts\nHot Food Stalls',
        "Zoë's Restaurant\nTable Reservations\nWine Bar",
        'Doctor Muñoz\nPersonal Training\nSports Clinic',
        'Doctor Ramón Ortiz\nGeneral Practice\nAppointments',
        'Björk Concert\nDoors Open 7 PM\nNo Re-entry',
        'Tables 2×4 Available\nRestaurant\nBookings',
      ])
        if (detectReadAloudTextLanguage(text) != 'en') text,
    ], isEmpty);
  });

  // EST, UN and the e of e-mail are Romance function words too ("est", "un",
  // "e"), and English signs with one were judged without the shared words
  // (SPEECH-34 line 1). Written in capitals with only English words with
  // lower-case letters beside them, or after a clock time or AM/PM in text
  // with lower-case letters (a time zone ending a sign), they are
  // abbreviations and count for neither side, as PM does; they counted
  // against English among the words after the first fix. An all-caps heading
  // keeps its function words, also over title-case lines, which that fix read
  // as English, and so does a word between numbers ("2 ET 3").
  test('English signs with EST, UN or e-mail are English; all-caps headings '
      'keep their function words', () {
    expect([
      for (final text in [
        'Transport Updates 6 AM EST\nTrain Services Resume',
        'Concert Starts 8 PM EST\nGeneral Admission',
        'Festival Information\nConcert 8 PM ET\nGeneral Admission',
        'UN Headquarters Visitor Centre\nGuided Tours\nPhoto Desk',
        'UN Plaza Hotel\nRestaurant\nConference Rooms',
        'UN Climate Summit\nPress Accreditation\nMedia Centre',
        'Hotel Central\nE-mail Service\nRestaurant',
        'Client Service by E-mail\nPersonal Guide',
        'Hotel Reservations\nE-mail Service Desk\nRestaurant Bookings',
        'Restaurant\nTable Reservations by E-mail\nBar',
        'Taxi Service\nHotel Transfers\nBookings by E-mail',
        'Concert Tickets\nGeneral Admission\nDoors 8 PM ET',
        'Board Meeting\nConference Room\nTuesday 3 PM ET',
        'Season Final\nLive Broadcast\nKickoff 7:30 PM ET',
        'Season Final\nLive Broadcast\nKickoff 7pm ET',
        'Charity Concert\nTickets Available\nSaturday 7 PM ET',
        'Customer Support Hours\nMonday to Friday\n9 AM to 5 PM EST',
      ])
        if (detectReadAloudTextLanguage(text) != 'en') text,
    ], isEmpty);
    expect([
      for (final text in [
        'Um hotel central e um restaurante popular.',
        'HOTEL CENTRAL ET RESTAURANT\nPARKING PRIVE',
        'HOTEL DE LA GARE\nRESTAURANT\nPARKING',
        'HOTEL DE LA GARE\nRestaurant\nParking',
        'HOTEL LE CENTRAL\nRestaurant\nTerrasse',
        'HOTEL DE LA PLAGE\nRestaurant\nParking',
        'RESTAURANT LE CENTRAL\nHotel\nParking',
        'Hotel Central\nChambres 2 ET 3 Lits\nParking',
      ])
        if (detectReadAloudTextLanguage(text) == 'en') text,
    ], isEmpty);
  });

  // Beside a word that isn't English or is shared with that language ("UN
  // Restaurante", "Restaurant LE Gourmet"), a capital function word may be the
  // word: the shared words count for neither side, so these stay foreign,
  // while "UN Plaza" above stays English (REG-251 line 2).
  test('capital function words inside a foreign name stay foreign', () {
    expect([
      for (final text in [
        'Hotel Central\nUN Restaurante Popular\nParking',
        'Hotel Central\nUM Restaurante Popular\nEstacionamento',
        'Hotel Central\nUNE Terrasse Panoramique\nParking',
        'Hotel Central\nRestaurant LE Gourmet\nParking',
        'Hotel Central\nRestaurant DU Port\nParking',
        'Hotel Central\nRestaurant DES Pins\nTerrasse',
        'Hotel Central\nRestaurante LOS Arcos\nParking',
      ])
        if (detectReadAloudTextLanguage(text) == 'en') text,
    ], isEmpty);
  });

  // Beside a capital UN, a title-case word Buddy didn't know as English
  // ("Delegates", "Rooftop") made UN a possible Spanish or French word, so
  // these English signs got the English-only notice, as did signs with other
  // unlisted sign words ("Terrace", "Luggage", "Shuttle"; SPEECH-34.1).
  // Everyday sign words are in english_words.dart now, each in the list its
  // use in other languages calls for; "plaza" and "spa" are not, as they would
  // read the first two Spanish signs as English, and buffet, cafeteria,
  // concierge and valet count for neither side: counted as English, they read
  // the third as English. delegation (also German, Swedish and Danish) and
  // summit (an Italian and German loanword) count for neither side too (REG-253
  // line 1). "Summit Delegation / Shuttle Service / Lobby", a German sign made
  // of English words only, stayed foreign until a few unknown words stopped
  // refusing English text (owner request, 2026-11-14): now it is read in
  // English, as Kokoro reads each of its words.
  test('English signs with UN beside sign words are English; Spanish signs '
      'with plaza, spa or buffet stay foreign', () {
    expect([
      for (final text in [
        'UN Plaza Hotel\nRooftop Bar\nConference Rooms',
        'Hotel Restaurant\nUN Delegates Lounge\nConference Rooms',
        'Hotel Central\nUN Conference Delegates\nRestaurant',
        'Welcome UN Delegates\nRegistration Desk\nLevel 2',
        'Crème Brûlée Festival\nRestaurant Terrace\nLive Music',
        'Lost Property\nLeft Luggage\nLockers',
        'Zürich Airport Shuttle\nHotel Transfers\nTaxi Rank',
        'Summit Delegation\nShuttle Service\nLobby',
      ])
        if (detectReadAloudTextLanguage(text) != 'en') text,
    ], isEmpty);
    expect([
      for (final text in [
        'Hotel Plaza\nRestaurante\nParking Gratuito',
        'Hotel Spa\nPiscina Climatizada\nParking',
        'Buffet Libre\nCafeteria Central\nAparcacoches Valet',
      ])
        if (detectReadAloudTextLanguage(text) == 'en') text,
    ], isEmpty);
  });

  // The sign words count for neither side, so German, Dutch and Romance signs
  // with hotel, restaurant or central and at most one other word reached the
  // common-English share and were read in the English voice (REG-254 line 2).
  // Beside a word known to be another language's ("Garderobe", "Toilettes",
  // "und") they still don't count as English. With nothing foreign beside them
  // they and their plurals are English words (SPEECH-35 line 1): a sign of
  // English words and one unknown word ("Fietsenstalling") is read in English
  // (owner request, 2026-11-14).
  test('foreign signs with sign words and a foreign word stay foreign; '
      'English signs with their plurals are English', () {
    expect([
      for (final text in [
        'Hotel Restaurant\nConcierge\nGarderobe\nLift',
        'Hotel Restaurant\nBuffet\nLounge Bar\nTerras',
        'Hotel Central\nCafeteria\nTiefgarage',
        'Restaurant Central\nLounge\nToilettes',
        'Hotel Popular\nLounge Bar\nAparcamiento',
        'Buffets und Snacks\nHotel Restaurant\nBiergarten',
        'Lounges og Restaurant\nShop\nToiletter\nElevator',
        'Shuttles zum Hotel\nTickets\nShop\nParkhaus',
      ])
        if (detectReadAloudTextLanguage(text) == 'en') text,
    ], isEmpty);
    expect([
      for (final text in [
        'Executive Lounges\nHotel Shuttles\nValet',
        'Hotel Restaurant\nLounge Bar\nConcierge\nValet',
        'Rooftop Lounge\nHotel Restaurant\nValet Parking',
        'Breakfast Buffet\nLobby Level\nFitness Centre',
        'Hotel Restaurant\nLounge\nFietsenstalling\nLift',
      ])
        if (detectReadAloudTextLanguage(text) != 'en') text,
    ], isEmpty);
  });

  // mi, Spanish and Italian for "my", counted against English in signs giving
  // distances in miles, and with two of them and no English function word the
  // prose guard read these English signs as foreign (REG-263 line 28). In lower
  // case after a number it is the unit, an abbreviation that counts for
  // neither side; "Mi casa" and a lower-case mi with no number before it keep
  // their function word.
  test('English signs with distances in miles are English; Spanish with mi '
      'stays Spanish', () {
    expect([
      for (final text in [
        'Bike Path\nDowntown 6 mi\nRiverside Park 2 mi',
        'Next Exit 3 mi\nGas Food Lodging\nRest Area 12 mi',
        'Riverwalk\nMuseum District 1 mi\nStadium 3 mi',
      ])
        if (detectReadAloudTextLanguage(text) != 'en') text,
    ], isEmpty);
    expect(
      detectReadAloudTextLanguage(
        'Mi casa está muy cerca de la playa y del puerto.',
      ),
      'es',
    );
    expect(
      detectReadAloudTextLanguage(
        'Hotel Popular\nCafeteria Central\nmi Buffet',
      ),
      isNot('en'),
    );
  });

  // Kokoro reads a dictionary word in English and spells any other Latin word,
  // so a few names, dishes, brands or foreign words must not refuse English
  // text (owner request, 2026-11-14). They counted against English, and
  // English signs with plural sign words, menus with dishes or accented
  // loanwords and replies with a brand or a German place name got the
  // English-only notice; now only words known to be another language's count
  // against English, wherever the n-gram guess ranks it.
  test('English with a few foreign or unknown words is read in English', () {
    expect([
      for (final text in [
        'Crème Brûlée\nChocolate Mousse\nLemon Tart',
        'Crème Brûlée\nApple Crumble\nVanilla Ice Cream',
        'Desserts\nTiramisu\nApple Crumble\nVanilla Ice Cream',
        'Sushi Platter\nMiso Soup\nEdamame\nGreen Tea',
        'Jalapeño Poppers\nNachos Grande\nChicken Quesadilla',
        'Airport Shuttles\nHotel Lounges\nTaxi Rank',
        'Visitor Badges\nSecurity Desk\nLobby',
        'Departure Lounges\nGates 1 to 20\nShuttles',
        'Hotel Shuttles\nRooftop Lounges\nConcierge',
        'Dr Peña\nFamily Clinic\nAppointments',
        'Meet me at Schloss Neuschwanstein, near Füssen.',
        'Hey, Klarna Ratenkauf approved, payment due Monday.',
        'Sure, Xiaomi Redmi Note arrives Tuesday via Cainiao.',
        'Thanks! Booking.com confirmed Ferienwohnung Alpenblick for Friday.',
      ])
        if (detectReadAloudTextLanguage(text) != 'en') text,
    ], isEmpty);
  });

  // Foreign prose has its function words, and foreign signs their sign words
  // ("Piscina", "Tiefgarage"): they count against English, and prose with
  // more foreign function words than English ones stays foreign however many
  // of its other words are English. A foreign sign word that looks like an
  // English inflection ("Soldes": sold) counts as foreign too.
  test('foreign prose and signs with English words stay foreign', () {
    expect([
      for (final text in [
        'Le site internet propose une version mobile.',
        'Das Team hat das Update für die App heute released.',
        'Bitte schick mir den Report und die Slides bis Freitag.',
        'Ik heb een meeting met de manager over het budget.',
        'Kun je de slides voor de meeting van morgen checken?',
        'Vi har ett meeting med teamet om budgeten i morgon.',
        'Tenemos una meeting con el team de marketing mañana.',
        'Ho mandato il file con il budget al team di marketing.',
        'Hotel am See\nRestaurant und Bar\nParkplatz',
        'Hotel de la Plage\nRestaurant\nParking',
        'Hotel og Restaurant\nParkering\nHeis',
        'Hotel Central\nLounge\nPiscina Exterior',
        'Hotel Restaurant\nLounge\nTiefgarage\nAufzug',
        'Kino\nKasse\nEingang\nAusgang\nGarderobe',
        'Boutique Design\nSoldes\nAccessoires\nParfums',
      ])
        if (detectReadAloudTextLanguage(text) == 'en') text,
    ], isEmpty);
  });

  // A text marked foreign only by its sign words ("Tiefgarage", "Garderobe"),
  // accented words or a capital function word inside a name ("UN
  // Restaurante"), with no foreign function word read as the word, is too
  // short for the n-gram guess to name its language: it named Spanish for
  // these German signs and Portuguese for the Spanish one. Such text has no
  // language, so Kokoro's notice says "this language", even where the guess
  // was right, prose included; a function word ("und") keeps the guess
  // (owner, 2026-11-15: REG-263 line 14, B).
  test(
    'foreign text marked only by sign or accented words names no language',
    () {
      for (final text in [
        'Hotel Central\nRestaurant\nTiefgarage',
        'Hotel Restaurant\nConcierge\nGarderobe\nLift',
        'Hotel Central\nRestaurante\nParking Gratuito',
        'Lounges\nRaucherbereich\nToiletten\nAusgang',
        'Hôtel Central\nRestaurant Traditionnel\nParking',
        'Hotel Central\nUN Restaurante Popular\nParking',
        'Hotel Central\nUM Restaurante Popular\nEstacionamento',
        'Hotel Central\nLE Lobby Bar\nTerrasse',
        'Hola, ¿cómo estás? Me alegra mucho verte hoy.',
        'Olá, tudo bem? Hoje vamos conversar sobre música.',
      ]) {
        expect(detectReadAloudTextLanguage(text), 'und', reason: text);
      }
      expect(
        detectReadAloudTextLanguage(
          'Hotel am See\nRestaurant und Bar\nParkplatz',
        ),
        'de',
      );
    },
  );

  // Short German and Danish sentences with one small word Buddy knew ("ein",
  // "om") and two that look English were read in English. das, im, sie,
  // unser, unsere, gerne and oft are foreign small words now; English that
  // uses them stays English (owner, 2026-11-15: REG-263 line 27, C).
  test(
    'short German and Danish sentences with their small words are foreign',
    () {
      expect([
        for (final text in [
          'Unser Nachbar hat ein neues rotes Auto gekauft.',
          'Sie liest im Winter gerne ein gutes Buch.',
          'Im Winter gehen wir oft zusammen Ski fahren.',
          'Børnene leger gerne ude i haven om sommeren.',
        ])
          if (detectReadAloudTextLanguage(text) == 'en') text,
      ], isEmpty);
      expect([
        for (final text in [
          'im going to the store later, do you need anything from there?',
          'im not sure what time the meeting starts tomorrow morning',
          'Das Boot is a classic war film that most critics still praise',
          'Sie and Nathan met at the conference in Boston last year',
          'oft quoted lines from old films rarely sound the same today',
          'im so tired after the long flight, talk tomorrow ok',
          'Gerne Street Market opens every Saturday with fresh produce',
        ])
          if (detectReadAloudTextLanguage(text) != 'en') text,
      ], isEmpty);
    },
  );

  // Kokoro would drop another script's letters, so text with Chinese in it is
  // still refused: it is Chinese when Han dominates, and otherwise the English
  // voice's script gate (SherpaOnnxTts's firstUnsupported on each segment)
  // rejects the segment and reports its script (2026-11-05 record).
  test('text with Chinese characters is still refused', () {
    expect(detectReadAloudTextLanguage('今天天气很好。'), 'zh');
    for (final text in [
      'In Chinese you say 今天 for today.',
      'Nice day today. 今天天气很好。',
    ]) {
      expect(
        [
          for (final segment in segmentForSpeech(text))
            if (segment.trim().isNotEmpty)
              SupportedScripts.english.firstUnsupported(segment),
        ],
        contains(SpeechScript.han),
        reason: text,
      );
    }
  });

  // Terse English (notes, labels, a greeting with a name) often has none of
  // the English-only words, and the detector named Danish, French, Catalan,
  // Afrikaans or Norwegian for it; most of its words are common English words.
  test('terse English replies, greetings and labels are read as English', () {
    expect([
      for (final text in _terseEnglishReplies)
        if (detectReadAloudTextLanguage(text) != 'en') text,
    ], isEmpty);
  });

  // A few English words (loanwords, a quoted phrase, or unmarked Vietnamese:
  // thể or thế as "the", thêm as "them", thật as "that", thân as "than", ít as
  // "it") must not make a foreign line English, also when another language
  // (Irish) ranks first and Vietnamese below English.
  test('foreign lines with some English words are not read as English', () {
    expect([
      for (final text in [
        'Das Meeting ist um zehn, bring bitte deinen Laptop mit.',
        'De deadline is vrijdag, stuur me de slides vóór die tijd.',
        'Le meeting est à dix heures, apporte ton laptop.',
        'Kannst du mir den Link zum Meeting per Mail schicken?',
        'Bisa kirim link meeting lewat email sekarang?',
        'Pakisend naman ang link ng meeting sa email ko.',
        'En inglés se dice good morning por la mañana.',
        'Ban co the giup toi lam bai tap ve nha khong?',
        'Ban co the noi cham hon mot chut duoc khong?',
        'Cam on ban rat nhieu, hen gap lai ngay mai.',
        'Toi dang di lam, toi se goi lai cho ban sau nhe.',
        'Chung ta co the di an toi o nha hang gan day.',
        'Ban co the cho toi muon cuon sach do mot tuan khong?',
        'Ban co the gui cho toi tai lieu qua email khong?',
        'Ban co the noi them ve ke hoach cua ban khong?',
        'The thao giup co the khoe manh va tinh than vui ve.',
        'Toi can them mot it thoi gian nua de lam xong.',
        'Ban co the cho toi them it thoi gian duoc khong?',
        'Ban co the giai thich them mot chut khong?',
        'That tiec la toi khong the den du dam cuoi cua ban.',
      ])
        if (detectReadAloudTextLanguage(text) == 'en') text,
    ], isEmpty);
  });

  // Letters with tone marks (Latin Extended Additional) count toward the
  // 30-letter minimum, so a short Vietnamese sentence is detected rather than
  // taking the short-text fallback. It names no language: only its accented
  // words mark it (REG-263 line 14, B).
  test('a short Vietnamese sentence with tone marks is not English', () {
    expect(
      detectReadAloudTextLanguageOrNull(
        'Chị tôi sống ở Hà Nội và làm việc ở bệnh viện.',
      ),
      'und',
    );
  });

  test('a Chinese reply with a code block is Chinese', () {
    expect(
      detectReadAloudTextLanguage(
        '这是修改后的代码：\n\n```dart\nfinal sorted = [...names]..sort((a, b) => '
        'a.compareTo(b));\nprint(sorted.join(\', \'));\n```',
      ),
      'zh',
    );
  });

  test('the English-only live recognizer is bypassed for other languages', () {
    expect(supportsOnDeviceLiveStt('en'), isTrue);
    expect(supportsOnDeviceLiveStt('en-US'), isTrue);
    expect(supportsOnDeviceLiveStt(null), isTrue);
    for (final language in ['es', 'fr', 'hi', 'it', 'ja', 'pt', 'zh']) {
      expect(supportsOnDeviceLiveStt(language), isFalse, reason: language);
    }
  });

  test('SenseVoice is used only for the languages in its model', () {
    for (final language in ['en', 'zh', 'yue', 'ja', 'ko']) {
      expect(supportsSenseVoiceLanguage(language), isTrue, reason: language);
    }
    for (final language in ['es', 'fr', 'hi', 'it', 'pt']) {
      expect(supportsSenseVoiceLanguage(language), isFalse, reason: language);
    }
  });

  test('the default speaker is the offered, recommended voice', () {
    expect(
      callVoiceBySid(kDefaultKokoroSpeaker)?.note,
      CallVoiceNote.recommended,
    );
  });

  test('the retired English sid zero is not in the replacement picker', () {
    expect(callVoiceBySid(0), isNull);
  });
}

/// Short English replies and labels of 30-120 letters, code included. Before
/// close English was preferred, the detector named another language for 27.
const _shortEnglishReplies = [
  'Yes, that works. Let me know if you need anything else.',
  'Absolutely, let me know if you need anything else.',
  'Happy birthday! I hope you have a wonderful day.',
  'That sounds great, I am looking forward to it.',
  'Good morning! How did you sleep last night?',
  'Welcome back! What would you like to do today?',
  'Thanks so much, that really helps a lot.',
  'Thanks for letting me know, I appreciate it.',
  'Sure, I can help you with that right now.',
  'Of course! Here is a quick summary for you.',
  'Of course, I’d be happy to help. What do you want to know?',
  'I am sorry to hear that. Is there anything I can do?',
  'Sorry, I did not catch that. Could you say it again?',
  'Sorry for the late reply, I was in a meeting.',
  'Not yet, but I will finish it by Friday.',
  'I’m on my way, I’ll be there in five minutes.',
  'It’s a good idea, but we should test it first.',
  'That makes sense. We can start on Monday.',
  'Done! The file has been saved to your folder.',
  'Let me check that for you, one moment please.',
  'Congratulations on the new job, well done!',
  'Have a safe trip and enjoy your holiday.',
  'Good night, sleep well and sweet dreams.',
  'Hi Anna! Lunch at noon still works for me.',
  'It is raining here, so bring an umbrella.',
  'Rain is expected later, so take an umbrella.',
  'Bring a jacket, it gets cold after sunset.',
  'Drink plenty of water and get some rest.',
  'Add salt, pepper and a little olive oil.',
  'Water boils at one hundred degrees at sea level.',
  'At work we use Slack, Jira and GitHub for everything.',
  'In Spanish you say buenos días for good morning.',
  'The word Schadenfreude means joy at someone else’s misfortune.',
  'Ich bin ein Berliner is a famous line from a speech by Kennedy.',
  // Foreign names.
  'Jürgen and François will join the call from München.',
  'Søren Kierkegaard was a Danish philosopher and writer.',
  'Björk is a singer from Reykjavík in Iceland.',
  'São Paulo is the largest city in Brazil.',
  'Nguyễn and Đặng are common family names in Vietnam.',
  'Ask Zoë or Chloé, they booked the hotel in Zürich.',
  'Dvořák wrote the New World Symphony in America.',
  'We visited Kraków, Wrocław and Gdańsk last summer.',
  'Ask Siobhán, she knows the area around Dún Laoghaire.',
  'Our guide in Kyoto was named Hiroshi Tanaka.',
  // Signs and labels, as OCR reads them.
  'Exit\nEmergency exit only\nKeep door closed',
  'Total due: 42.50\nThank you for shopping with us!',
  'Opening hours\nMon-Fri 9:00-17:00\nSat 10:00-14:00\nClosed on Sundays and '
      'public holidays',
  // Markdown.
  '**Summary:** the meeting moved to Thursday at noon.',
  '**Tip:** save your work often so nothing gets lost.',
  '## Next steps\n\n- Review the draft\n- Send it to Anna\n- Book the room',
  '### Ingredients\n- Two eggs\n- One cup of flour\n- A pinch of salt',
  '- Milk\n- Eggs\n- Bread\n- Butter and some cheese',
  '1. Preheat the oven.\n2. Mix the flour and sugar.\n3. Bake for twenty '
      'minutes.',
  'You can read more in the [official guide](https://example.com/guide).',
  '> Be kind whenever possible.\n\nThat quote is from the Dalai Lama.',
  '| Day | Plan |\n|---|---|\n| Mon | Gym |\n| Tue | Rest |\n\nThat is your '
      'plan for the week, with a rest day in between.',
  // Code is not read aloud, so it must not decide the language.
  'Here you go:\n\n```json\n{\n  "name": "buddy",\n  "version": "1.2.0",\n'
      '  "dependencies": { "dayjs": "^1.11.10" }\n}\n```',
  'Here you go:\n\n```dart\nfinal sorted = [...names]..sort((a, b) => '
      'a.compareTo(b));\nprint(sorted.join(\', \'));\n```',
  'Sure, this should do it:\n\n```yaml\nservices:\n  db:\n    image: '
      'postgres:16\n    environment:\n      POSTGRES_PASSWORD: secret\n```',
  'Here is a quick example:\n\n```python\nimport json\ndata = '
      'json.loads(text)\nprint(data["name"])\n```',
];

/// Short greetings, questions, notes and labels. Before common English words
/// counted, the detector named another language for 17 of them.
const _terseEnglishReplies = [
  "Good morning, Anna! Ready for today's lesson?",
  'Good evening! Did you have a nice weekend?',
  'Hello Maria, nice to meet you. Where are you from?',
  'Hi Tom! Are you free for lunch on Friday?',
  'Ready for a quick quiz on phrasal verbs?',
  'Today we will learn twenty new kitchen words.',
  'Could you repeat the last sentence more slowly?',
  'Shall we review the irregular verbs once more?',
  'Morning, Giulia! Did the package arrive?',
  'Perfect pronunciation, Carlos. Try the next word.',
  'Almost right, Lena. Remember the past tense.',
  'Alright, I set a reminder for nine tomorrow morning.',
  'Noted. Reminder set for Monday morning.',
  'Reminder: team standup moves to ten tomorrow.',
  'Understood, I will avoid technical jargon.',
  'Okay, timer set for twenty minutes.',
  'Got it, I will remind you at six tonight.',
  'Medium heat, stir often, add garlic last.',
  'Arrays start at index zero in most languages.',
  'Recursion needs a base case, otherwise it never ends.',
  'Lunch today: pasta salad, apple, sparkling water.',
  'Monthly budget: rent, food, transport, savings.',
  'Note to self: buy milk, bread and batteries.',
  'Storage almost full, delete some old videos.',
  'Traffic jam ahead, consider another route.',
  'Weekend forecast: cloudy Saturday, sunny Sunday.',
  'Flight BA 287 lands at Heathrow at noon.',
  // Signs and labels, as OCR reads them.
  'Library rules: no food, no drinks, quiet please.',
  'Fire extinguisher inside cabinet.\nBreak glass in case of fire.',
  'Order number 4521.\nCheeseburger, fries, cola.\nTotal 12.40',
  'Ticket valid for one adult, single journey.',
  'Platform two, departure eight fifteen, delayed.',
  'Wet floor, caution, slippery surface.',
  'Breakfast served daily from seven to ten.',
];
