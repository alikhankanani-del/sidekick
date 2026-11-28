"""Sidekick's local neural voice: keeps Kokoro loaded and turns sentences into WAV files.

Protocol (one JSON object per line):
  stdin  {"id": 1, "text": "Hello.", "voice": "af_heart", "speed": 1.0}
  stdout {"id": 1, "path": "/tmp/…wav", "seconds": 1.2, "ms": 180}   or {"id": 1, "error": "…"}
Prints {"ready": true, "voices": [...]} once the model is loaded.
"""
import json, os, sys, tempfile, time

import numpy as np
import onnxruntime as ort
import soundfile as sf
from kokoro_onnx import Kokoro

ort.set_default_logger_severity(3)  # errors only; the fp16 model triggers many harmless warnings

here = sys.argv[1]
out_dir = tempfile.mkdtemp(prefix="sidekick-voice-")
kokoro = Kokoro(os.path.join(here, "kokoro-v1.0.fp16.onnx"), os.path.join(here, "voices-v1.0.bin"))
# kokoro-onnx passes `speed` as int32 for this model family, but the fp16 export expects float32.
_speed = next((i for i in kokoro.sess.get_inputs() if i.name == "speed"), None)
if _speed is not None and "float" in _speed.type:
    _run = kokoro.sess.run
    def _run_with_float_speed(outputs, feeds, *args, **kwargs):
        if "speed" in feeds:
            feeds = dict(feeds, speed=np.asarray(feeds["speed"], dtype=np.float32))
        return _run(outputs, feeds, *args, **kwargs)
    kokoro.sess.run = _run_with_float_speed

print(json.dumps({"ready": True, "voices": sorted(kokoro.get_voices())}), flush=True)

n = 0
for line in sys.stdin:
    try:
        req = json.loads(line)
        t0 = time.time()
        lang = "en-gb" if req.get("voice", "").startswith("b") else "en-us"
        samples, rate = kokoro.create(req["text"], voice=req.get("voice", "af_heart"), speed=float(req.get("speed", 1.0)), lang=lang)
        n += 1
        path = os.path.join(out_dir, f"s{n % 64}.wav")
        sf.write(path, samples, rate)
        print(json.dumps({"id": req.get("id"), "path": path, "seconds": len(samples) / rate,
                          "ms": int((time.time() - t0) * 1000)}), flush=True)
    except Exception as e:  # keep serving; report the problem to Sidekick
        print(json.dumps({"id": (req.get("id") if isinstance(req, dict) else None), "error": str(e)}), flush=True)
