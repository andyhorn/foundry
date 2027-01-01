import 'dart:io';

import 'package:foundry/foundry.dart';

Future<void> main(List<String> args) async {
  exitCode = await FoundryCli().run(args);
}
