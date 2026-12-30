"""tux-framework (componente Mojo): abstracción de hardware heterogéneo nativa.

Este paquete no importa `max.*`: el soporte GPU/inferencia MAX vive en
`tux-framework-gpu` y los contratos compartidos en `tux-framework-common`.
"""

comptime VERSION = "0.1.0"

from contracts.domain import (
    Arch,
    BackendId,
    DeviceKind,
    MemorySpace,
    MicroArch,
    OS,
    Vendor,
)
from contracts.errors import HalError, HalErrorKind
from contracts.tensor import MAX_TENSOR_RANK, QuantFormat, Tensor, TensorDType
from contracts.capabilities import CapabilitySet, DeviceDescriptor, DeviceGraph
from tux_framework.core.runtime import Runtime
from memory.arena import ArenaAllocator, Allocator
from memory.buffer import Buffer
from contracts.placement import PlacementPolicy, choose_policy
from contracts.gpu_iface import (
    GpuBackend,
    GpuCalibrator,
    GpuMeasure,
    GpuProvider,
)
from tux_framework.memory.zerocopy import (
    DmaBufAllocator,
    UnifiedAppleAllocator,
    ZeroCopyInfo,
    ZeroCopyKind,
)
from tux_framework.memory.pool import BufferPool, MAX_POOL_SLOTS, POOL_ALIGN
from tux_framework.exec.event import Event
from tux_framework.exec.graph import CommandGraph, CommandNode, MAX_GRAPH_NODES
from tux_framework.exec.stream import Stream
from tux_framework.exec.task import Task
from tux_framework.exec.reactor import (
    PARK_SLICE_NS,
    SPIN_BUDGET_CYCLES,
    Reactor,
    ReactorKind,
    cpu_relax,
    read_hw_cycles,
)
from tux_framework.exec.executor import (
    Executor,
    HalExecutor,
    MAX_INFLIGHT_TASKS,
    SLOT_ALIGN,
    TASK_RING_BYTES,
    TaskKind,
    TaskPriority,
    TaskResult,
    TaskRingBuffer,
    TaskSlot,
    TaskState,
    first_set_bit,
    popcount64,
    replay_graph_exec,
)
from tux_framework.exec.coro_ops import (
    AwaitOutcome,
    await_event,
    await_event_deterministic,
    await_join,
    await_join_array,
    await_race,
    await_race_array,
    event_word,
    event_words,
    run_await_event,
    run_await_join,
    run_await_race,
)
from tux_framework.dispatch.table import DispatchSlot, DispatchTable, OpId, Tier
from tux_framework.dispatch.cost import CostModel
from tux_framework.dispatch.fusion import fuse_map2, fuse_scale_bias
from tux_framework.dispatch.fusion import (
    fuse_scale_bias_gpu,
    op_scale_f32,
    op_bias_f32,
)
from tux_framework.plugin.driver_abi import PluginInfo, PluginManifest
from tux_framework.plugin.loader import load_manifest, resolve_library_path
from tux_framework.backend.plugin_bridge import PluginBackend, PluginBridge
from tux_framework.crc.params import CrcParams, width_mask
from tux_framework.crc.engine import crc_compute, crc_compute_table, crc_compute_auto
from tux_framework.crc.engine import crc_compute_checked, crc_validate_params
from tux_framework.crc.engine import is_crc32c_reflected, is_crc32_ieee_reflected
from tux_framework.crc.software import crc32c_slicing8, crc32_ieee_slicing8
from tux_framework.crc.hw import CrcPath, CrcPlan, crc32c_hardware
from tux_framework.crc.hw import crc_compute_plan, crc_compute_plan_checked
from tux_framework.crc.hw import crc_compute_alg_plan, crc_compute_named_plan
from tux_framework.crc.hw import crc_hardware_available
from tux_framework.crc.catalog import CrcAlgorithm, CRC_COUNT, all_crc_algorithms
from tux_framework.crc.catalog import (
    crc_name,
    crc_params,
    crc_find,
    crc_fold_constants,
)
from tux_framework.crc.catalog import (
    crc_compute_alg,
    crc_compute_alg_table,
    crc_compute_named,
)
from tux_framework.crc.clmul import clmul_available_compiled, clmul_supported_params
from tux_framework.crc.clmul import crc_compute_clmul, crc_compute_clmul_alg
from tux_framework.api.hal import (
    Config,
    crc,
    crc32c,
    crc_backend,
    device_count,
    diagnose,
)
from tux_framework.api.hal import discover, has_crc_hw, has_gpu
from tux_framework.api.hal import reduce_f32, scale_f32, map_f32
from tux_framework.api.hal import discover_with_gpu, reduce_f32_gpu, scale_f32_gpu
from tux_framework.crypto.params import (
    AES_BLOCK_BYTES,
    GCM_TAG_BYTES,
    AesKey,
    CipherAlg,
)
from tux_framework.crypto.params import (
    CipherMode,
    aes_zeroize,
    alg_key_bytes,
    alg_rounds,
)
from tux_framework.crypto.params import secure_zero
from tux_framework.crypto.aes_soft import aes_expand_key, aes_sbox_byte
from tux_framework.crypto.aes_soft import sub_bytes_16, inv_sub_bytes_16
from tux_framework.crypto.aes_hw import aes_hw_compiled
from tux_framework.crypto.ghash import GHash, U128, clmul_hw_compiled, ghash_mul
from tux_framework.crypto.engine import CryptoBackend, CryptoPath, CryptoPlan
from tux_framework.crypto.engine import aes_hardware_compiled
from tux_framework.api.hal import aes_cbc_decrypt, aes_cbc_encrypt, aes_ctr
from tux_framework.api.hal import aes_decrypt_block, aes_ecb_decrypt, aes_ecb_encrypt
from tux_framework.api.hal import aes_encrypt_block, aes_gcm_decrypt, aes_gcm_encrypt
from tux_framework.api.hal import aes_key, crypto_backend, crypto_self_test, has_aes_hw
from tux_framework.api.hal import Csprng, random_bytes, sha_backend, has_sha_hw
from tux_framework.api.hal import has_vaes, has_vpclmulqdq
from tux_framework.api.hal import sha256, sha384, sha512, hmac_sha256, hmac_sha512
from tux_framework.crypto.sha import ShaPath, ShaPlan, sha_ni_compiled
from tux_framework.crypto.drbg import CtrDrbg
from tux_framework.crypto.drbg import CTR_DRBG_MAX_REQUEST, CTR_DRBG_RESEED_INTERVAL
from tux_framework.crypto.drbg import CTR_DRBG_SEED_BYTES
from tux_framework.crypto.engine import crypto_self_test as crypto_kats
from tux_framework.sys.tuning import (
    TUNE_MAX_CPUS,
    TUNE_MAX_IRQS,
    TuneOutcome,
    TuningState,
    cgroup_v2_available,
    cgroup_writable,
    cmdline_isolated_cpus,
    format_cpumask_hex,
    format_cpumask_list,
    housekeeping_cpus,
    irq_affinity_cpus,
    online_cpu_ids,
    parse_cpumask_hex,
    parse_thp_policy,
    smt_siblings,
    write_sysfs,
)
from tux_framework.sys.log import Logger
from tux_framework.sys.signals import (
    SIGNAL_PIPE_WRITE_FD,
    SIGNAL_SIGINT,
    SIGNAL_SIGPIPE,
    SIGNAL_SIGTERM,
    StopWatcher,
    install_sigpipe_ignore,
)
from tux_framework.ipc.shm_page import ShmPage
from tux_framework.ipc.uds_server import (
    DEFAULT_LISTEN_BACKLOG,
    DEFAULT_SOCKET_MODE,
    POLLERR,
    POLLHUP,
    POLLIN,
    POLLNVAL,
    POLLOUT,
    PeerCred,
    accept_client,
    build_listen_socket,
    close_fd,
    get_peer_credentials,
    poll_entries_fill,
    poll_entries_revents,
    poll_wait,
    set_nonblock_cloexec,
    unlink_path,
    write_all,
)

from tux_framework.ipc.shm_channel import (
    SHM_ABI_VERSION,
    SHM_MAGIC,
    SHM_PAYLOAD_BYTES,
    SHM_SLOT_BYTES,
    ShmChannel,
    ShmHeader,
    ShmRingCtrl,
    ShmSlot,
    ShmSlotMeta,
    ShmTicket,
    shm_header_new,
)
from tux_framework.ipc.uds_client import (
    DEFAULT_UDS_PATH,
    UdsClient,
    build_sockaddr_un,
    connect_unix,
    map_shm_fd,
    recv_fd,
)
from tux_framework.ipc.corert import (
    CORERT_APP_NAME_LEN,
    CORERT_COREFLAG_HOUSEKEEPING,
    CORERT_COREFLAG_ISOLATABLE,
    CORERT_COREFLAG_SMT,
    CORERT_FLAG_FORCE,
    CORERT_MAX_CPUS,
    CORERT_MSG_BYTES,
    CORERT_PROTO_MAGIC,
    CORERT_PROTO_VERSION,
    CORERT_RSP_BENCH,
    CORERT_RSP_COMMAND_LIST,
    CORERT_RSP_CORES,
    CORERT_RSP_ERROR,
    CORERT_RSP_OK,
    CORERT_RSP_OS_CAPABILITIES,
    CORERT_RSP_STATUS,
    CORERT_SOCKET_PATH_PRIMARY,
    CORERT_SOCKET_PATH_TMP,
    CORERT_SOCKET_PATH_VAR,
    CORERT_TEXT_LEN,
    CorertClient,
    CorertCmd,
    CorertCoreState,
    CorertCoreTopology,
    CorertError,
    CorertMsg,
    CorertProfile,
    CorertState,
    corert_available,
    corert_cmd_from_code,
    corert_core_state_name,
    corert_detail_to_string,
    corert_error_response,
    corert_msg_decode,
    corert_msg_encode,
    corert_msg_init,
    corert_msg_send,
    corert_msg_set_text,
    corert_msg_valid,
    corert_ok_response,
    corert_parse_core_topology,
    corert_profile_name,
    corert_response_init,
    corert_set_app_name_from_string,
    corert_set_detail_from_string,
    corert_set_text_from_app_name,
    corert_set_text_from_detail,
    corert_socket_path,
    corert_state_name,
    corert_strerror,
    corert_text_from_msg,
    corert_app_name_from_msg,
    corert_app_name_to_string,
)
from tux_framework.rt.corert import CorertSession
from tux_framework.net.raw_l2 import (
    RAW_L2_BPF_BUFSIZE,
    RAW_L2_MAC_BYTES,
    RAW_L2_MAX_FRAME,
    RawL2Backend,
    RawL2Socket,
    bpf_next_record,
    interface_mac,
    link_bps as l2_link_bps,
    raw_l2_available,
)
from tux_framework.rt.fastclock import (
    BUCKET_NS,
    HEARTBEAT_TIMEOUT_NS,
    HIST_BUCKETS,
    LatencyHistogram,
    TscClock,
    affinity_cpu_mask,
    affinity_mask_for_cpus,
    heartbeat_expired,
    mlock_all,
    pin_to_cpu,
    pin_to_cpus,
    read_tsc,
)
from tux_framework.rt.policy import (
    CorePlan,
    KernelRtInfo,
    MIN_CORES_FOR_CONTROL,
    MIN_CORES_FOR_RT,
    NO_CPU,
    RtBinding,
    RtClass,
    RtMode,
    RtSupport,
    bind_current,
    bind_rt,
    detect_kernel_rt,
    effective_mode,
    parse_kernel_rt,
    plan_cores,
    requires_dedicated_core,
    rt_priority,
    select_cpu,
)
from tux_framework.rt.sched import (
    MAX_CPU_IDS,
    CpuList,
    cpu_is_isolated,
    isolated_cpus,
    online_cpus,
    parse_cpu_list,
    set_fifo_current,
)
from tux_framework.rt.tdma import (
    MAX_TDMA_WINDOWS,
    TdmaCycle,
    TokenBucket,
)
from tux_framework.storage.resilience import (
    GOLDEN_TRAILER_BYTES,
    WAL_HDR_BYTES,
    WalWriter,
    golden_crc,
    golden_load,
    golden_save,
    record_crc,
    wal_replay_count,
)
from tux_framework.gpu.hw import NativeGpuCaps, native_gpu_descriptor, probe_native_gpu
from tux_framework.gpu.init import GpuInitPlan, init_native_gpu
from tux_framework.gpu.kernels import (
    native_fuse_linear_f32,
    native_reduce_f32,
    native_scale_f32,
)
from tux_framework.gpu.driver import NativeGpuDriver
from tux_framework.sys.dynlib import (
    executable_dir,
    find_library,
    library_candidates,
    open_library,
    resolve_symbol,
)
from tux_framework.sys.fswatcher import (
    FS_EVENT_SLOTS,
    FsEvent,
    FsEventKind,
    NativeFsWatcher,
)
from tux_framework.threads import (
    COND_BYTES,
    MUTEX_BYTES,
    AtomicCounter,
    AtomicFlag,
    CondVar,
    CondVarRef,
    Mutex,
    MutexRef,
    PoolTaskFn,
    StartFn,
    TaskFn,
    ThreadGroup,
    ThreadHandle,
    TypedPool,
    WorkerFn,
    WorkerPool,
    WorkFn,
    atomic_fence_acquire,
    atomic_fence_release,
    atomic_fetch_add,
    atomic_load_acquire,
    atomic_load_relaxed,
    atomic_store_relaxed,
    atomic_store_release,
    current_thread_id,
    join_all,
    num_cpus,
    parallel_for,
    pin_current_to_cpu,
    spawn_n,
    yield_now,
)
from tux_framework.hardware import (
    ThermalThreshold,
    ThermalReading,
    ThermalState,
    init as thermal_init,
    update_reading as thermal_update_reading,
)
