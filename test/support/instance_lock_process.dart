import 'dart:convert';
import 'dart:io';

import 'package:buddy/app/instance_lock.dart';

Future<void> main(List<String> arguments) async {
  final lock = AppInstanceLock();
  try {
    await lock.acquire(Directory(arguments[0]));
  } on InstanceAlreadyRunningException {
    stdout.writeln('busy');
    return;
  }
  stdout.writeln('ready');
  if (arguments[1] == 'hold') {
    await stdin.transform(utf8.decoder).transform(const LineSplitter()).first;
  }
  await lock.close();
}
