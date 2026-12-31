"""A small window playing an almost silent A (440 Hz, amplitude 90 out of 32768). usage: player.py <folder> [seconds]
Never pass a volume to pw-play: the PC remembers it for every player of music."""
import gi, math, struct, subprocess, sys, wave
gi.require_version('Gtk', '3.0'); from gi.repository import Gtk
T = sys.argv[1]; n = int(sys.argv[2]) if len(sys.argv) > 2 else 9
with wave.open(T + "/la.wav", "wb") as w:
    w.setnchannels(2); w.setsampwidth(2); w.setframerate(48000); w.writeframes(b"".join(struct.pack("<hh", *[int(90 * math.sin(2 * math.pi * 440 * i / 48000))] * 2) for i in range(4800)) * 10 * n)
w = Gtk.Window(title='Joueur'); w.set_default_size(300, 200); w.connect('destroy', Gtk.main_quit); w.show_all()
p = subprocess.Popen(['pw-play', T + '/la.wav']); open(T + '/pid', 'w').write(str(p.pid)); Gtk.main(); p.kill()
