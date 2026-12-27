"""Suite de conformidad del ABI de plugins y del plugin de ejemplo."""

from std.testing import TestSuite, assert_equal, assert_true

from tux_framework.backend.plugin_bridge import PluginBackend, PluginBridge
from contracts.domain import BackendId, DeviceKind
from contracts.errors import HalError, HalErrorKind
from tux_framework.plugin.driver_abi import tux_framework_ABI_VERSION
from tux_framework.plugin.hooks import GenericHooks, default_generic_hooks
from tux_framework.plugin.loader import load_manifest, resolve_library_path
from plugins.example.hooks import HOOKS_VERSION, make_hooks
from plugins.example.targets import TARGET_BACKEND, TARGET_ENTRY_SYMBOL
from plugins.example.targets import TARGET_KIND, TARGET_LIBRARY, TARGET_NAME


def test_manifest_contract() raises:
    var manifest = load_manifest("plugins/example/plugin.toml")
    assert_true(manifest.name == TARGET_NAME)
    assert_equal(manifest.abi_version, tux_framework_ABI_VERSION)
    assert_equal(manifest.kind, TARGET_KIND)
    assert_equal(manifest.backend, TARGET_BACKEND)
    assert_equal(manifest.wcet_ns, UInt32(50000))


def test_manifest_extended_contract() raises:
    var manifest = load_manifest("plugins/example/plugin.toml")
    assert_equal(manifest.library, TARGET_LIBRARY)
    assert_equal(manifest.entry_symbol, TARGET_ENTRY_SYMBOL)


def test_resolve_library_path() raises:
    var resolved = resolve_library_path(TARGET_LIBRARY)
    assert_true(resolved.endswith(".so") or resolved.endswith(".dylib"))
    assert_true("libtux_framework_example_driver" in resolved)

    var explicit = resolve_library_path("plugins/example/driver")
    assert_true(explicit.endswith(".so") or explicit.endswith(".dylib"))
    assert_true(explicit.startswith("plugins/example/driver"))

    var raised = False
    try:
        _ = resolve_library_path("")
    except HalError as error:
        raised = error.kind == HalErrorKind.plugin_load_failed
    assert_true(raised)


def test_bridge_validates_manifest() raises:
    var bridge = PluginBridge.open("plugins/example/plugin.toml")
    assert_true(bridge.is_ready())
    assert_equal(bridge.manifest.name, TARGET_NAME)


def test_loader_rejects_bad_abi() raises:
    var raised = False
    try:
        _ = load_manifest("tests/fixtures/plugin_bad_abi.toml")
    except HalError as error:
        raised = error.kind == HalErrorKind.plugin_load_failed
    assert_true(raised)


def test_loader_rejects_missing_file() raises:
    var raised = False
    try:
        _ = load_manifest("tests/fixtures/does_not_exist.toml")
    except HalError as error:
        raised = error.kind == HalErrorKind.plugin_load_failed
    assert_true(raised)


def test_hooks_contract() raises:
    var generic = default_generic_hooks()
    assert_equal(generic.device_kind(), DeviceKind.accelerator)
    assert_equal(generic.backend(), BackendId.unknown)
    assert_equal(generic.hooks_version(), 1)

    var example = make_hooks()
    assert_equal(example.device_kind(), TARGET_KIND)
    assert_equal(example.backend(), TARGET_BACKEND)
    assert_equal(example.hooks_version(), HOOKS_VERSION)

    var direct = GenericHooks(DeviceKind.fpga, BackendId.xrt)
    assert_equal(direct.device_kind(), DeviceKind.fpga)
    assert_equal(direct.backend(), BackendId.xrt)


def test_backend_loads_example_driver() raises:
    var backend = PluginBackend.load("plugins/example/plugin.toml")
    assert_true(backend.is_loaded())
    assert_true(backend.is_healthy())
    assert_equal(backend.device_count, UInt32(1))
    assert_equal(backend.manifest.name, TARGET_NAME)
    assert_equal(backend.manifest.backend, TARGET_BACKEND)
    assert_true(backend.self_test())


def test_backend_rejects_missing_library() raises:
    var raised = False
    try:
        var backend = PluginBackend.load(
            "tests/fixtures/plugin_missing_lib.toml"
        )
        _ = backend.is_healthy()
    except HalError as error:
        raised = error.kind == HalErrorKind.plugin_load_failed
    assert_true(raised)


def test_backend_rejects_bad_entry_symbol() raises:
    var raised = False
    try:
        var backend = PluginBackend.load(
            "tests/fixtures/plugin_bad_symbol.toml"
        )
        _ = backend.is_healthy()
    except HalError as error:
        raised = error.kind == HalErrorKind.plugin_load_failed
    assert_true(raised)


def test_backend_rejects_missing_entry_symbol() raises:
    var raised = False
    try:
        var backend = PluginBackend.load("tests/fixtures/plugin_no_entry.toml")
        _ = backend.is_healthy()
    except HalError as error:
        raised = error.kind == HalErrorKind.plugin_load_failed
    assert_true(raised)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
