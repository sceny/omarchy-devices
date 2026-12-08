package rig.clip;

import android.content.ClipData;
import android.os.IBinder;
import java.lang.reflect.Method;

// Prints the text of the phone's primary clip, or nothing when it has none.
// Run as the shell uid through app_process (as scrcpy's server is): Android
// lets the shell read the clipboard in the background, which an app may not
// since Android 10. ServiceManager and IClipboard are hidden, so both are
// reached by reflection; getPrimaryClip's arguments grew with Android
// (package; + user; + attribution tag; + device), and the method is matched
// by its count.
public class Main {
  static final String SHELL = "com.android.shell";

  // A read that fails exits 2, so it is never taken for an empty clipboard.
  public static void main(String[] args) {
    try {
      read();
    } catch (Throwable e) {
      System.err.println("rigclip: " + e);
      System.exit(2);
    }
  }

  static void read() throws Exception {
    Class<?> sm = Class.forName("android.os.ServiceManager");
    IBinder binder = (IBinder) sm.getMethod("getService", String.class).invoke(null, "clipboard");
    Class<?> stub = Class.forName("android.content.IClipboard$Stub");
    Object clipboard = stub.getMethod("asInterface", IBinder.class).invoke(null, binder);
    ClipData clip = null;
    boolean asked = false;
    for (Method m : clipboard.getClass().getMethods()) {
      if (!m.getName().equals("getPrimaryClip")) continue;
      asked = true;
      switch (m.getParameterTypes().length) {
        case 1: clip = (ClipData) m.invoke(clipboard, SHELL); break;
        case 2: clip = (ClipData) m.invoke(clipboard, SHELL, 0); break;
        case 3: clip = (ClipData) m.invoke(clipboard, SHELL, null, 0); break;
        case 4: clip = (ClipData) m.invoke(clipboard, SHELL, null, 0, 0); break;
        default: asked = false; continue;
      }
      break;
    }
    if (!asked) throw new NoSuchMethodException("IClipboard.getPrimaryClip with 1 to 4 arguments");
    if (clip == null || clip.getItemCount() == 0) return;
    CharSequence text = clip.getItemAt(0).getText();
    if (text != null) System.out.print(text);
  }
}
