#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include "flutter/generated_plugin_registrant.h"
#include "incoming_file_argument.h"
#include "../../lib/core/incoming_file_inbox.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char **dart_entrypoint_arguments;
  FlMethodChannel *incoming_channel;
  FlMethodChannel *lifecycle_channel;
  IncomingFileInbox *incoming_inbox;
  guint raise_retry_id;
  guint raise_retries_left;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Dart drains all paths only after its handler is attached. Until then opens
// stay native, rather than overflowing Flutter's single-message buffer.
static void incoming_method_call_cb(FlMethodChannel *channel,
                                    FlMethodCall *method_call,
                                    gpointer user_data) {
  g_autoptr(FlMethodResponse) response = nullptr;
  MyApplication *self = MY_APPLICATION(user_data);
  if (g_strcmp0(fl_method_call_get_name(method_call), "getPendingFiles") == 0) {
    g_autoptr(FlValue) paths = fl_value_new_list();
    for (const auto &path : self->incoming_inbox->Drain()) {
      fl_value_append_take(paths, fl_value_new_string(path.c_str()));
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(paths));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(method_call, response, nullptr);
}

// Brings the window forward. A plain present isn't enough on GNOME: GTK stamps
// it with Buddy's last input, older than the close that asked for it, so the
// focus-stealing check keeps the window down. The request answers the user's
// own close, so on X11 it carries the X server's current time; on Wayland the
// plain present is all GTK offers.
static void present_window(GtkWindow *window) {
  gtk_window_deiconify(window);
  guint32 time = GDK_CURRENT_TIME;
#ifdef GDK_WINDOWING_X11
  GdkWindow *gdk_window = gtk_widget_get_window(GTK_WIDGET(window));
  if (gdk_window != nullptr && GDK_IS_X11_WINDOW(gdk_window)) {
    time = gdk_x11_get_server_time(gdk_window);
  }
#endif
  gtk_window_present_with_time(window, time);
}

static gboolean window_iconified(GtkWindow *window) {
  GdkWindow *gdk_window = gtk_widget_get_window(GTK_WIDGET(window));
  return gdk_window != nullptr &&
         (gdk_window_get_state(gdk_window) & GDK_WINDOW_STATE_ICONIFIED) != 0;
}

// GNOME ignores a request to bring a minimized window back while its overview
// is open, and doesn't act on it later. So while the window stays minimized,
// ask again every half second for 15 seconds: closing Buddy from the overview
// brings it forward once the user leaves the overview.
static gboolean raise_retry_cb(gpointer user_data) {
  MyApplication *self = MY_APPLICATION(user_data);
  GtkWindow *window = gtk_application_get_active_window(GTK_APPLICATION(self));
  if (window == nullptr || !window_iconified(window) ||
      --self->raise_retries_left == 0) {
    self->raise_retry_id = 0;
    return G_SOURCE_REMOVE;
  }
  present_window(window);
  return G_SOURCE_CONTINUE;
}

// Dart asks this before its quit question shows or comes back (REG-217):
// closing a minimized Buddy from GNOME's overview leaves it minimized, so the
// question would wait out of sight.
static void lifecycle_method_call_cb(FlMethodChannel *channel,
                                     FlMethodCall *method_call,
                                     gpointer user_data) {
  g_autoptr(FlMethodResponse) response = nullptr;
  MyApplication *self = MY_APPLICATION(user_data);
  if (g_strcmp0(fl_method_call_get_name(method_call), "raise") == 0) {
    GtkWindow *window =
        gtk_application_get_active_window(GTK_APPLICATION(self));
    if (window != nullptr) {
      present_window(window);
      self->raise_retries_left = 30;
      if (self->raise_retry_id == 0) {
        self->raise_retry_id = g_timeout_add(500, raise_retry_cb, self);
      }
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(method_call, response, nullptr);
}

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication *self, FlView *view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Implements GApplication::activate.
static void my_application_activate(GApplication *application) {
  GtkWindow *existing =
      gtk_application_get_active_window(GTK_APPLICATION(application));
  if (existing != nullptr) {
    gtk_window_present(existing);
    return;
  }
  MyApplication *self = MY_APPLICATION(application);
  GtkWindow *window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));

  // Use a header bar when running in GNOME as this is the common style used
  // by applications and is the setup most users will be using (e.g. Ubuntu
  // desktop).
  // If running on X and not using GNOME then just use a traditional title bar
  // in case the window manager does more exotic layout, e.g. tiling.
  // If running on Wayland assume the header bar will work (may need changing
  // if future cases occur).
  gboolean use_header_bar = TRUE;
#ifdef GDK_WINDOWING_X11
  GdkScreen *screen = gtk_window_get_screen(window);
  if (GDK_IS_X11_SCREEN(screen)) {
    const gchar *wm_name = gdk_x11_screen_get_window_manager_name(screen);
    if (g_strcmp0(wm_name, "GNOME Shell") != 0) {
      use_header_bar = FALSE;
    }
  }
#endif
  if (use_header_bar) {
    GtkHeaderBar *header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
    gtk_widget_show(GTK_WIDGET(header_bar));
    gtk_header_bar_set_title(header_bar, "Buddy");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, "Buddy");
  }

  gtk_window_set_default_size(window, 1280, 720);

  // Bundle the icon for window managers that use the window pixbuf. GNOME's
  // dock uses the matching desktop entry instead (also for X11); make linux
  // registers that entry explicitly, while packages install it system-wide.
  gboolean icon_set = FALSE;
  {
    g_autofree gchar *exe_path = g_file_read_link("/proc/self/exe", nullptr);
    if (exe_path != nullptr) {
      g_autofree gchar *exe_dir = g_path_get_dirname(exe_path);
      g_autofree gchar *icon_path =
          g_build_filename(exe_dir, "data", "app_icon.png", nullptr);
      if (g_file_test(icon_path, G_FILE_TEST_EXISTS)) {
        g_autoptr(GError) icon_error = nullptr;
        g_autoptr(GdkPixbuf) icon =
            gdk_pixbuf_new_from_file(icon_path, &icon_error);
        if (icon != nullptr) {
          gtk_window_set_icon(window, icon);
          gtk_window_set_default_icon(icon);
          icon_set = TRUE;
        } else {
          g_warning("Failed to load window icon %s: %s", icon_path,
                    icon_error->message);
        }
      }
    }
  }
  if (!icon_set) {
    gtk_window_set_icon_name(window, APPLICATION_ID);
  }

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView *view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#000000");
  fl_view_set_background_color(view, &background_color);
  // APP-10's 360x480 minimum is Buddy's own area, as on macOS and Windows:
  // asked of the view itself, so GTK adds the header bar and the invisible
  // shadow margins of a client-decorated window around it. A geometry hint
  // on the window (GTK 3.20 and later ignore its widget argument) took them
  // out of the 360x480, leaving Buddy about 314x387 on GNOME, under the
  // minimum-size view's 320x400, which then covered Buddy as the window
  // stopped.
  gtk_widget_set_size_request(GTK_WIDGET(view), 360, 480);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->incoming_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)), "incoming_file",
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      self->incoming_channel, incoming_method_call_cb, self, nullptr);
  self->lifecycle_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)), "app/lifecycle",
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      self->lifecycle_channel, lifecycle_method_call_cb, self, nullptr);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

static int my_application_command_line(GApplication *application,
                                       GApplicationCommandLine *command_line) {
  MyApplication *self = MY_APPLICATION(application);
  int argc = 0;
  g_auto(GStrv) arguments =
      g_application_command_line_get_arguments(command_line, &argc);
  g_application_activate(application);
  if (g_application_command_line_get_is_remote(command_line)) {
    for (int index = 1; index < argc; index++) {
      g_autofree gchar *path =
          incoming_file_argument_path(command_line, arguments[index]);
      if (path == nullptr) {
        g_application_command_line_printerr(
            command_line, "Cannot open non-local file: %s\n", arguments[index]);
        return 1;
      }
      if (self->incoming_inbox->Enqueue(path) && self->incoming_channel != nullptr) {
        fl_method_channel_invoke_method(self->incoming_channel,
                                        "pendingFilesAvailable", nullptr,
                                        nullptr, nullptr, nullptr);
      }
    }
  }
  return 0;
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication *application,
                                                  gchar ***arguments,
                                                  int *exit_status) {
  MyApplication *self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s; continuing without desktop uniqueness",
              error->message);
    // No session bus must not prevent recovery UI. The data-folder lock in
    // Dart remains authoritative even across different desktop sessions.
    g_application_set_flags(
        application, static_cast<GApplicationFlags>(
                         g_application_get_flags(application) |
                         G_APPLICATION_NON_UNIQUE));
    g_clear_error(&error);
    if (!g_application_register(application, nullptr, &error)) {
      g_warning("Failed to register non-unique application: %s", error->message);
      *exit_status = 1;
      return TRUE;
    }
  }

  return FALSE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication *application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication *application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject *object) {
  MyApplication *self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  g_clear_object(&self->incoming_channel);
  g_clear_object(&self->lifecycle_channel);
  g_clear_handle_id(&self->raise_retry_id, g_source_remove);
  delete self->incoming_inbox;
  self->incoming_inbox = nullptr;
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass *klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->command_line = my_application_command_line;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication *self) {
  self->incoming_inbox = new IncomingFileInbox();
}

MyApplication *my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  return MY_APPLICATION(
      g_object_new(my_application_get_type(), "application-id", APPLICATION_ID,
                   "flags", G_APPLICATION_HANDLES_COMMAND_LINE, nullptr));
}
