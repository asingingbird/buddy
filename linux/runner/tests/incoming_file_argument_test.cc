// Build with gio-2.0 pkg-config flags, then run under dbus-run-session.
// This exercises the same native resolver as Buddy using two real GApplications.
#include "../incoming_file_argument.h"
#include "../../../lib/core/incoming_file_inbox.h"
#include <glib/gstdio.h>
#include <unistd.h>

struct Pending {
  GMainLoop* loop;
  gchar* output = nullptr;
  gchar* error_output = nullptr;
  GError* error = nullptr;
  gboolean success = FALSE;
};

static int on_command_line(GApplication*, GApplicationCommandLine* command_line,
                           gpointer data) {
  int argc = 0;
  g_auto(GStrv) arguments =
      g_application_command_line_get_arguments(command_line, &argc);
  g_assert_cmpint(argc, ==, 2);
  g_autofree gchar* path =
      incoming_file_argument_path(command_line, arguments[1]);
  if (path == nullptr) return 1;
  auto inbox = static_cast<IncomingFileInbox*>(data);
  g_assert_false(inbox->Enqueue(path));
  g_application_command_line_print(command_line, "%s", path);
  return 0;
}

static void completed(GObject* source, GAsyncResult* result, gpointer data) {
  auto pending = static_cast<Pending*>(data);
  pending->success = g_subprocess_communicate_utf8_finish(
      G_SUBPROCESS(source), result, &pending->output, &pending->error_output,
      &pending->error);
  g_main_loop_quit(pending->loop);
}

static void assert_remote_path(const gchar* exe,
                               const gchar* working_directory,
                               const gchar* argument, const gchar* expected) {
  g_autoptr(GSubprocessLauncher) launcher = g_subprocess_launcher_new(
      static_cast<GSubprocessFlags>(G_SUBPROCESS_FLAGS_STDOUT_PIPE |
                                    G_SUBPROCESS_FLAGS_STDERR_PIPE));
  g_subprocess_launcher_set_cwd(launcher, working_directory);
  g_autoptr(GError) launch_error = nullptr;
  g_autoptr(GSubprocess) child = g_subprocess_launcher_spawn(
      launcher, &launch_error, exe, argument, nullptr);
  g_assert_no_error(launch_error);
  g_assert_nonnull(child);
  g_autoptr(GMainLoop) loop = g_main_loop_new(nullptr, FALSE);
  Pending pending{loop};
  const guint timeout = g_timeout_add_seconds(10, [](gpointer) -> gboolean {
    g_error("Remote command-line forwarding timed out");
    return G_SOURCE_REMOVE;
  }, nullptr);
  g_subprocess_communicate_utf8_async(child, nullptr, nullptr, completed, &pending);
  g_main_loop_run(loop);
  g_source_remove(timeout);
  g_assert_no_error(pending.error);
  g_assert_true(pending.success);
  if (expected == nullptr) {
    g_assert_false(g_subprocess_get_successful(child));
  } else {
    g_assert_true(g_subprocess_get_successful(child));
    g_assert_cmpstr(pending.output, ==, expected);
  }
  g_free(pending.output);
  g_free(pending.error_output);
}

int main(int argc, char** argv) {
  if (argc == 2) {
    g_autoptr(GApplication) remote = g_application_new(
        g_getenv("BUDDY_ARGUMENT_TEST_ID"), G_APPLICATION_HANDLES_COMMAND_LINE);
    return g_application_run(remote, argc, argv);
  }
  g_autofree gchar* exe = g_canonicalize_filename(argv[0], nullptr);
  g_autofree gchar* original_cwd = g_get_current_dir();
  g_autofree gchar* id = g_strdup_printf("io.github.asingingbird.buddy.argumenttest.p%d", getpid());
  g_setenv("BUDDY_ARGUMENT_TEST_ID", id, TRUE);
  g_autoptr(GApplication) primary = g_application_new(id, G_APPLICATION_HANDLES_COMMAND_LINE);
  IncomingFileInbox inbox;
  g_signal_connect(primary, "command-line", G_CALLBACK(on_command_line), &inbox);
  g_autoptr(GError) error = nullptr;
  g_assert_true(g_application_register(primary, nullptr, &error));
  g_assert_no_error(error);
  g_autofree gchar* directory_a = g_dir_make_tmp("buddy-primary-XXXXXX", &error);
  g_assert_no_error(error);
  g_autofree gchar* directory_b = g_dir_make_tmp("buddy-secondary-XXXXXX", &error);
  g_assert_no_error(error);
  g_assert_cmpint(g_chdir(directory_a), ==, 0);
  const char* names[] = {"file.bbk", "file.bs", "file.json"};
  for (const char* name : names) {
    g_autofree gchar* expected = g_build_filename(directory_b, name, nullptr);
    assert_remote_path(exe, directory_b, name, expected);
  }
  assert_remote_path(exe, directory_b, "https://example.com/file.bbk", nullptr);
  const auto queued = inbox.Drain();
  g_assert_cmpuint(queued.size(), ==, G_N_ELEMENTS(names));
  for (size_t index = 0; index < queued.size(); index++) {
    g_autofree gchar* expected = g_build_filename(directory_b, names[index], nullptr);
    g_assert_cmpstr(queued[index].c_str(), ==, expected);
  }
  g_assert_true(inbox.Drain().empty());
  g_assert_cmpint(g_chdir(original_cwd), ==, 0);
  g_rmdir(directory_a);
  g_rmdir(directory_b);
  return 0;
}
