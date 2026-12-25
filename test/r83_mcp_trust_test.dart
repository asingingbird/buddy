import 'dart:convert';

import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/mcp/buddy_agents_server.dart';
import 'package:flutter_test/flutter_test.dart';

/// Round 83, the owner's answer of 2026-11-18, REG-272.psl A: Buddy carries
/// the Public Suffix List and checks a server's and its page's registrable
/// domain against it, keeping its own lists for the platforms the list
/// lacks, so every platform where anyone can get an address reads
/// Third-party.
///
/// Each verdict is the one `mcp_server_propose` reports to the helper
/// (`shownAs`), which the card shows: the helper calls each server official
/// on the domain given. Only APIs older than this round are used, so the
/// file runs on the code before it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late BuddyAgentsServer server;
  setUp(() {
    server = BuddyAgentsServer(
      library: () => const AgentLibrary(agents: [], skills: []),
      onPropose: (d) => d.id,
      onProposeServer: (p) => p.id,
    );
  });

  Future<String> shownAs(String url, String? domain, String page) async {
    final r = await server.callTool('mcp_server_propose', {
      'name': 'Acme',
      'url': url,
      'auth': 'bearer',
      'publisher': 'Acme',
      'official': true,
      'publisherDomain': ?domain,
      'sourceUrl': page,
      'summary': 'Notes.',
    });
    expect(r.isError, isFalse, reason: jsonEncode(r.structured));
    return (r.structured! as Map)['shownAs'] as String;
  }

  /// A server and its page on [host], said to be official on [domain].
  (String, String, String) on(String host, String domain) =>
      ('https://$host/mcp', domain, 'https://$host/');

  group('platforms that read Official without the list', () {
    // The hosts the check of round 82 (chkws2) found reading Official, each
    // as its probe called it.
    final found = {
      'app.github.dev': on('abc-8080.app.github.dev', 'app.github.dev'),
      'github.dev': on('abc-8080.app.github.dev', 'github.dev'),
      'devtunnels.ms': on('x1y2.usw2.devtunnels.ms', 'devtunnels.ms'),
      'amplifyapp.com': on('main.d1abc.amplifyapp.com', 'amplifyapp.com'),
      'awsapprunner.com': on(
        'abc.us-east-1.awsapprunner.com',
        'awsapprunner.com',
      ),
      'cfargotunnel.com': on('abc.cfargotunnel.com', 'cfargotunnel.com'),
      'tunnelmole.net': on('abc.tunnelmole.net', 'tunnelmole.net'),
      'loclx.io': on('abc.loclx.io', 'loclx.io'),
      'zrok.io': on('abc.share.zrok.io', 'zrok.io'),
      'sslip.io': on('1-2-3-4.sslip.io', 'sslip.io'),
      'nip.io': on('1.2.3.4.nip.io', 'nip.io'),
      'csb.app': on('abc.csb.app', 'csb.app'),
      'northflank.app': on('abc.northflank.app', 'northflank.app'),
      'zeabur.app': on('abc.zeabur.app', 'zeabur.app'),
      'edgeone.app': on('abc.edgeone.app', 'edgeone.app'),
      'oss-cn-hangzhou.aliyuncs.com': on(
        'abc.oss-cn-hangzhou.aliyuncs.com',
        'oss-cn-hangzhou.aliyuncs.com',
      ),
      'fc.aliyuncs.com': on(
        'abc.cn-hangzhou.fc.aliyuncs.com',
        'fc.aliyuncs.com',
      ),
      'r2.dev': on('abc.r2.dev', 'r2.dev'),
      'gitbook.io': on('abc.gitbook.io', 'gitbook.io'),
      'readthedocs.io': on('abc.readthedocs.io', 'readthedocs.io'),
      'webflow.io': on('abc.webflow.io', 'webflow.io'),
      'myshopify.com': on('abc.myshopify.com', 'myshopify.com'),
      'wordpress.com': on('abc.wordpress.com', 'wordpress.com'),
      'notion.site': on('abc.notion.site', 'notion.site'),
      'blogspot.co.uk': on('acme.blogspot.co.uk', 'blogspot.co.uk'),
      'vic.gov.au': on('mcp.vic.gov.au', 'vic.gov.au'),
    };
    test('the check found 26', () => expect(found, hasLength(26)));
    for (final MapEntry(key: name, value: (url, domain, page))
        in found.entries) {
      test('$name is third-party', () async {
        expect(await shownAs(url, domain, page), 'thirdParty');
      });
    }

    // A platform's customer holds a registrable domain of their own there,
    // but anyone can have one: still not a publisher's own domain.
    for (final host in [
      'abc.webflow.io',
      'abc.gitbook.io',
      'abc.readthedocs.io',
      'abc.myshopify.com',
      'abc.notion.site',
      'abc.r2.dev',
      'abc.csb.app',
      'd1abc.amplifyapp.com',
      'abc.wordpress.com',
      'abc-8080.app.github.dev',
    ]) {
      test('a customer\'s own name, $host, is third-party', () async {
        final (url, domain, page) = on(host, host);
        expect(await shownAs(url, domain, page), 'thirdParty');
      });
    }

    test(
      'a registry\'s suffix Buddy\'s lists lack is no publisher\'s',
      () async {
        // co.at is the Austrian registry's; *.ck makes every name one label
        // under ck a suffix, so co.ck is one too.
        expect(
          await shownAs(
            'https://mcp.acme.co.at/mcp',
            'co.at',
            'https://docs.acme.co.at/',
          ),
          'thirdParty',
        );
        expect(
          await shownAs(
            'https://mcp.acme.co.ck/mcp',
            'co.ck',
            'https://acme.co.ck/',
          ),
          'thirdParty',
        );
        expect(
          await shownAs(
            'https://mcp.foo.kawasaki.jp/mcp',
            'foo.kawasaki.jp',
            'https://mcp.foo.kawasaki.jp/',
          ),
          'thirdParty',
        );
      },
    );

    test('a name in another script, escaped by Uri, is a look-alike', () async {
      // 公司.cn is a registry's suffix, which the list writes in Chinese.
      expect(
        await shownAs(
          'https://mcp.公司.cn/mcp',
          '%e5%85%ac%e5%8f%b8.cn',
          'https://mcp.公司.cn/',
        ),
        'thirdParty',
      );
      expect(
        await shownAs(
          'https://mcp.bücher.de/mcp',
          'b%c3%bccher.de',
          'https://bücher.de/',
        ),
        'thirdParty',
      );
    });
  });

  group('what stays as it was', () {
    // The 35 real vendors the check kept Official, with their server and
    // page on their own domain.
    const vendors = [
      (
        'https://mcp.notion.com/mcp',
        'notion.com',
        'https://developers.notion.com/docs/mcp',
      ),
      (
        'https://mcp.linear.app/mcp',
        'linear.app',
        'https://linear.app/docs/mcp',
      ),
      (
        'https://mcp.atlassian.com/v1/mcp',
        'atlassian.com',
        'https://support.atlassian.com/rovo/',
      ),
      ('https://mcp.stripe.com', 'stripe.com', 'https://docs.stripe.com/mcp'),
      (
        'https://mcp.paypal.com/mcp',
        'paypal.com',
        'https://developer.paypal.com/tools/mcp-server/',
      ),
      (
        'https://mcp.squareup.com/mcp',
        'squareup.com',
        'https://developer.squareup.com/docs/mcp',
      ),
      (
        'https://mcp.intercom.com/mcp',
        'intercom.com',
        'https://developers.intercom.com/docs/guides/mcp',
      ),
      (
        'https://huggingface.co/mcp',
        'huggingface.co',
        'https://huggingface.co/settings/mcp',
      ),
      ('https://mcp.vercel.com', 'vercel.com', 'https://vercel.com/docs/mcp'),
      (
        'https://mcp.neon.tech/mcp',
        'neon.tech',
        'https://neon.tech/docs/ai/neon-mcp-server',
      ),
      (
        'https://mcp.supabase.com/mcp',
        'supabase.com',
        'https://supabase.com/docs/guides/getting-started/mcp',
      ),
      (
        'https://mcp.zapier.com/api/mcp/mcp',
        'zapier.com',
        'https://help.zapier.com/hc/en-us/articles/mcp',
      ),
      ('https://mcp.wix.com/mcp', 'wix.com', 'https://dev.wix.com/docs/mcp'),
      (
        'https://mcp.figma.com/mcp',
        'figma.com',
        'https://help.figma.com/hc/en-us/articles/mcp',
      ),
      (
        'https://mcp.box.com',
        'box.com',
        'https://developer.box.com/guides/box-mcp/',
      ),
      (
        'https://mcp.monday.com/mcp',
        'monday.com',
        'https://developer.monday.com/apps/docs/mcp',
      ),
      (
        'https://mcp.exa.ai/mcp',
        'exa.ai',
        'https://docs.exa.ai/reference/exa-mcp',
      ),
      ('https://mcp.deepwiki.com/mcp', 'deepwiki.com', 'https://deepwiki.com/'),
      (
        'https://docs.mcp.cloudflare.com/mcp',
        'cloudflare.com',
        'https://developers.cloudflare.com/agents/model-context-protocol/',
      ),
      (
        'https://mcp.amap.com/mcp',
        'amap.com',
        'https://lbs.amap.com/api/mcp-server/summary',
      ),
      (
        'https://mcp.map.baidu.com/mcp',
        'baidu.com',
        'https://lbsyun.baidu.com/faq/api?title=mcpserver',
      ),
      (
        'https://open.bigmodel.cn/api/mcp/web_search/mcp',
        'bigmodel.cn',
        'https://docs.bigmodel.cn/cn/guide/tools/web-search',
      ),
      (
        'https://knowledge-mcp.global.api.aws',
        'api.aws',
        'https://knowledge-mcp.global.api.aws/',
      ),
      ('https://mcp.data.gov.au/mcp', 'data.gov.au', 'https://data.gov.au/mcp'),
      (
        'https://mcp.rozetka.com.ua/mcp',
        'rozetka.com.ua',
        'https://rozetka.com.ua/mcp',
      ),
      ('https://mcp.yandex.ru/mcp', 'yandex.ru', 'https://yandex.ru/dev/mcp'),
      (
        'https://mcp.mercadolibre.com.ar/mcp',
        'mercadolibre.com.ar',
        'https://developers.mercadolibre.com.ar/mcp',
      ),
      (
        'https://mcp.tailscale.com/mcp',
        'tailscale.com',
        'https://tailscale.com/kb/mcp',
      ),
      ('https://mcp.ngrok.com/mcp', 'ngrok.com', 'https://ngrok.com/docs/mcp'),
      (
        'https://mcp.aws.amazon.com/mcp',
        'amazon.com',
        'https://docs.aws.amazon.com/mcp',
      ),
      ('https://mcp.azure.com/mcp', 'azure.com', 'https://learn.azure.com/mcp'),
      (
        'https://mcp.blogger.com/mcp',
        'blogger.com',
        'https://developers.blogger.com/mcp',
      ),
      (
        'https://mcp.1password.com/mcp',
        '1password.com',
        'https://developer.1password.com/docs/mcp',
      ),
      ('https://mcp.123.com/mcp', '123.com', 'https://123.com/docs'),
      ('https://mcp.x.com/mcp', 'x.com', 'https://docs.x.com/mcp'),
    ];
    test('35 vendors', () => expect(vendors, hasLength(35)));
    for (final (url, domain, page) in vendors) {
      test('$domain is official', () async {
        expect(await shownAs(url, domain, page), 'official');
      });
    }

    test('a vendor on a registry\'s second level is official', () async {
      for (final (url, domain, page) in [
        (
          'https://mcp.acme.co.uk/mcp',
          'acme.co.uk',
          'https://docs.acme.co.uk/',
        ),
        (
          'https://mcp.acme.co.at/mcp',
          'acme.co.at',
          'https://docs.acme.co.at/',
        ),
        ('https://mcp.acme.com.ua/mcp', 'acme.com.ua', 'https://acme.com.ua/'),
        // An exception rule: city.kawasaki.jp and www.ck are domains, under
        // their wildcards.
        (
          'https://mcp.city.kawasaki.jp/mcp',
          'city.kawasaki.jp',
          'https://www.city.kawasaki.jp/',
        ),
        ('https://mcp.www.ck/mcp', 'www.ck', 'https://www.ck/'),
        // A subdomain the vendor names, under its own domain.
        (
          'https://mcp.notion.com/mcp',
          'mcp.notion.com',
          'https://mcp.notion.com/docs',
        ),
      ]) {
        expect(await shownAs(url, domain, page), 'official', reason: url);
      }
    });

    test('round 82\'s strangers stay third-party', () async {
      for (final (host, domain) in [
        ('abc.lambda-url.us-east-1.on.aws', 'on.aws'),
        ('box.tail1234.ts.net', 'ts.net'),
        ('srv.tail1234.ts.net', 'tail1234.ts.net'),
        ('acme.azure-api.net', 'azure-api.net'),
        ('acme.blogspot.com', 'blogspot.com'),
        ('ab12-34-56.ngrok-free.dev', 'ngrok-free.dev'),
        ('mcp.gov.au', 'gov.au'),
        ('acme.eu.org', 'eu.org'),
        ('0x7f.0.0.1', '0x7f.0.0.1'),
        ('user-space.hf.space', 'user-space.hf.space'),
        ('abc.supabase.co', 'abc.supabase.co'),
        ('notion.vercel.app', 'vercel.app'),
        ('mcp.xn--ntion-zua.com', 'xn--ntion-zua.com'),
      ]) {
        final (url, d, page) = on(host, domain);
        expect(await shownAs(url, d, page), 'thirdParty', reason: host);
      }
    });

    test('a gallery entry is still the gallery\'s', () async {
      expect(
        await shownAs(
          'https://mcp.context7.com/mcp',
          'context7.com',
          'https://context7.com/',
        ),
        'gallery',
      );
    });
  });
}
