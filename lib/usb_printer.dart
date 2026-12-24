// Impresión directa (RAW) a una impresora instalada en Windows (USB),
// usando la cola de impresión (winspool.drv).
import 'dart:ffi';
import 'dart:io' show Platform;
import 'package:ffi/ffi.dart';

final class _PrinterInfo4 extends Struct {
  external Pointer<Utf16> name;
  external Pointer<Utf16> server;
  @Uint32()
  external int attributes;
}

final class _DocInfo1 extends Struct {
  external Pointer<Utf16> docName;
  external Pointer<Utf16> outputFile;
  external Pointer<Utf16> dataType;
}

final DynamicLibrary _spool = DynamicLibrary.open('winspool.drv');

final _enumPrinters = _spool.lookupFunction<
    Int32 Function(Uint32, Pointer<Utf16>, Uint32, Pointer<Uint8>, Uint32,
        Pointer<Uint32>, Pointer<Uint32>),
    int Function(int, Pointer<Utf16>, int, Pointer<Uint8>, int,
        Pointer<Uint32>, Pointer<Uint32>)>('EnumPrintersW');

final _openPrinter = _spool.lookupFunction<
    Int32 Function(Pointer<Utf16>, Pointer<IntPtr>, Pointer<Void>),
    int Function(
        Pointer<Utf16>, Pointer<IntPtr>, Pointer<Void>)>('OpenPrinterW');

final _startDoc = _spool.lookupFunction<
    Uint32 Function(IntPtr, Uint32, Pointer<_DocInfo1>),
    int Function(int, int, Pointer<_DocInfo1>)>('StartDocPrinterW');

final _startPage = _spool.lookupFunction<Int32 Function(IntPtr),
    int Function(int)>('StartPagePrinter');

final _write = _spool.lookupFunction<
    Int32 Function(IntPtr, Pointer<Uint8>, Uint32, Pointer<Uint32>),
    int Function(int, Pointer<Uint8>, int, Pointer<Uint32>)>('WritePrinter');

final _endPage = _spool.lookupFunction<Int32 Function(IntPtr),
    int Function(int)>('EndPagePrinter');

final _endDoc = _spool.lookupFunction<Int32 Function(IntPtr),
    int Function(int)>('EndDocPrinter');

final _closePrinter = _spool.lookupFunction<Int32 Function(IntPtr),
    int Function(int)>('ClosePrinter');

/// Nombres de las impresoras instaladas en Windows.
List<String> installedPrinters() {
  if (!Platform.isWindows) return [];
  const flags = 0x02 | 0x04; // locales y conectadas
  return using((arena) {
    final needed = arena<Uint32>();
    final count = arena<Uint32>();
    _enumPrinters(flags, nullptr, 4, nullptr, 0, needed, count);
    if (needed.value == 0) return <String>[];
    final buffer = arena<Uint8>(needed.value);
    if (_enumPrinters(
            flags, nullptr, 4, buffer, needed.value, needed, count) ==
        0) {
      return <String>[];
    }
    final info = buffer.cast<_PrinterInfo4>();
    return [
      for (var i = 0; i < count.value; i++) (info + i).ref.name.toDartString(),
    ];
  });
}

/// Manda los bytes ESC/POS tal cual. Devuelve null si salió bien.
String? printRaw(String printer, List<int> bytes) {
  if (!Platform.isWindows) return 'La impresión USB solo funciona en Windows.';
  return using((arena) {
    final handle = arena<IntPtr>();
    if (_openPrinter(
            printer.toNativeUtf16(allocator: arena), handle, nullptr) ==
        0) {
      return 'No se pudo abrir la impresora "$printer".';
    }
    final h = handle.value;
    try {
      final doc = arena<_DocInfo1>();
      doc.ref.docName = 'Ticket'.toNativeUtf16(allocator: arena);
      doc.ref.outputFile = nullptr;
      doc.ref.dataType = 'RAW'.toNativeUtf16(allocator: arena);
      if (_startDoc(h, 1, doc) == 0) {
        return 'Windows no pudo iniciar la impresión.';
      }
      try {
        if (_startPage(h) == 0) return 'Windows no pudo iniciar la página.';
        final data = arena<Uint8>(bytes.length);
        data.asTypedList(bytes.length).setAll(0, bytes);
        final written = arena<Uint32>();
        final ok = _write(h, data, bytes.length, written);
        _endPage(h);
        if (ok == 0 || written.value != bytes.length) {
          return 'No se pudo enviar el ticket completo a la impresora.';
        }
        return null;
      } finally {
        _endDoc(h);
      }
    } finally {
      _closePrinter(h);
    }
  });
}
