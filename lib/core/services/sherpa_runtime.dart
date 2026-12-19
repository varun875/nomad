import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

bool _ready = false;

/// Loads the sherpa native library once for this isolate.
void ensureSherpa() {
  if (_ready) return;
  sherpa.initBindings();
  _ready = true;
}
