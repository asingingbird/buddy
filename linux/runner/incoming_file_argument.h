#ifndef RUNNER_INCOMING_FILE_ARGUMENT_H_
#define RUNNER_INCOMING_FILE_ARGUMENT_H_

#include <gio/gio.h>

// A remote invocation's working directory belongs to its command line, not the
// primary instance. The caller owns the returned local path; nonlocal URIs
// return nullptr and must not be handed to Dart as a filesystem path.
inline gchar* incoming_file_argument_path(GApplicationCommandLine* command_line,
                                         const gchar* argument) {
  g_autoptr(GFile) file =
      g_application_command_line_create_file_for_arg(command_line, argument);
  return g_file_get_path(file);
}

#endif  // RUNNER_INCOMING_FILE_ARGUMENT_H_
