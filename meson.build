project('singularity-nearby', 'c',
  version: '0.1.0',
  meson_version: '>= 0.59.0'
)

i18n = import('i18n')
subdir('po')

default_relay = get_option('default_relay')
build_secrets = get_option('build_secrets')
python3 = find_program('python3', required: false)
if build_secrets != '' and python3.found() and import('fs').is_file(build_secrets)
  secret_relay = run_command(python3, files('data/build_relay.py'), build_secrets, check: false)
  if secret_relay.returncode() == 0 and secret_relay.stdout().strip() != ''
    default_relay = secret_relay.stdout().strip()
  endif
endif

foundation_binary = get_option('foundation_binary')

if get_option('legacy_vala')
  add_languages('vala', native: false)

  add_project_arguments('-DGETTEXT_PACKAGE="singularity-nearby"', language: 'c')

  glib_dep = dependency('glib-2.0')
  gio_dep = dependency('gio-2.0')
  gio_unix_dep = dependency('gio-unix-2.0')
  json_dep = dependency('json-glib-1.0')
  gee_dep = dependency('gee-0.8')
  soup_dep = dependency('libsoup-3.0')
  gnutls_dep = dependency('gnutls', version: '>= 3.6')
  posix_dep = meson.get_compiler('vala').find_library('posix')

  build_conf = configuration_data()
  build_conf.set('DEFAULT_RELAY', default_relay)
  build_conf.set('SYSCONFDIR', get_option('prefix') / get_option('sysconfdir'))
  build_conf.set('VERSION', meson.project_version())
  build_config = configure_file(
    input: 'legacy/src/build_config.vala.in',
    output: 'build_config.vala',
    configuration: build_conf,
  )

  helpers = static_library('nearby-helpers', 'legacy/src/certs.c', 'legacy/src/netif.c', 'legacy/src/envelope.c', 'legacy/src/crypto.c',
    dependencies: [glib_dep, gio_dep, gnutls_dep],
  )

  vala_args = ['--vapidir=' + meson.current_source_dir() / 'legacy/src', '--pkg=certs', '--pkg=netif', '--pkg=envelope', '--pkg=crypto']
  deps = [glib_dep, gio_dep, gio_unix_dep, json_dep, gee_dep, posix_dep, soup_dep]

  core_sources = [build_config] + files(
    'legacy/src/packet.vala',
    'legacy/src/config.vala',
    'legacy/src/mdns.vala',
    'legacy/src/link.vala',
    'legacy/src/lan.vala',
    'legacy/src/device.vala',
    'legacy/src/transfers.vala',
    'legacy/src/history.vala',
    'legacy/src/sinty_ai.vala',
    'legacy/src/visibility.vala',
    'legacy/src/owner.vala',
    'legacy/src/proto.vala',
  )

  service_sources = core_sources + files(
      'legacy/src/desktop.vala',
      'legacy/src/media.vala',
      'legacy/src/obex.vala',
      'legacy/src/service.vala',
      'legacy/src/collab.vala',
      'legacy/src/relay.vala',
      'legacy/src/net_transport.vala',
      'legacy/src/screen.vala',
      'legacy/src/app_move.vala',
      'legacy/src/app_audio_carry.vala',
      'legacy/src/app_cast.vala',
      'legacy/src/input_share.vala',
      'legacy/src/foreign.vala',
      'legacy/src/localsend.vala',
      'legacy/src/quickshare_wire.vala',
      'legacy/src/quickshare.vala',
      'legacy/src/bond.vala',
  )

  nearby_exe = executable('singularity-nearby',
    service_sources + files('legacy/src/main.vala'),
    dependencies: deps,
    link_with: helpers,
    include_directories: include_directories('legacy/src'),
    vala_args: vala_args,
    c_args: ['-DG_LOG_DOMAIN="singularity-nearby"'],
    install: true,
    install_dir: get_option('libexecdir'),
  )

  packet_test = executable('nearby-packet-test',
    core_sources + files('legacy/tests/packet_test.vala'),
    dependencies: deps,
    link_with: helpers,
    include_directories: include_directories('legacy/src'),
    vala_args: vala_args,
  )
  test('nearby-packet', packet_test, env: ['TMPDIR=' + meson.current_build_dir()])

  envelope_test = executable('nearby-envelope-test',
    files('legacy/tests/envelope_test.vala'),
    dependencies: deps,
    link_with: helpers,
    include_directories: include_directories('legacy/src'),
    vala_args: vala_args,
  )
  test('nearby-envelope', envelope_test)

  app_move_test = executable('nearby-app-move-test',
    service_sources + files('legacy/tests/app_move_test.vala'),
    dependencies: deps,
    link_with: helpers,
    include_directories: include_directories('legacy/src'),
    vala_args: vala_args,
  )
  test('nearby-app-move', app_move_test, env: ['TMPDIR=' + meson.current_build_dir()], timeout: 300)

  app_cast_test = executable('nearby-app-cast-test',
    service_sources + files('legacy/tests/app_cast_test.vala'),
    dependencies: deps,
    link_with: helpers,
    include_directories: include_directories('legacy/src'),
    vala_args: vala_args,
  )
  test('nearby-app-cast', app_cast_test, env: ['TMPDIR=' + meson.current_build_dir()], timeout: 120)

  collab_test = executable('nearby-collab-test',
    service_sources + files('legacy/tests/collab_test.vala'),
    dependencies: deps,
    link_with: helpers,
    include_directories: include_directories('legacy/src'),
    vala_args: vala_args,
  )
  test('nearby-collab', find_program('dbus-run-session'),
    args: ['--', collab_test],
    env: ['TMPDIR=' + meson.current_build_dir()],
  )

  screen_test = executable('nearby-screen-test',
    service_sources + files('legacy/tests/screen_test.vala'),
    dependencies: deps,
    link_with: helpers,
    include_directories: include_directories('legacy/src'),
    vala_args: vala_args,
  )
  test('nearby-screen', find_program('dbus-run-session'),
    args: ['--', screen_test],
    env: ['TMPDIR=' + meson.current_build_dir()],
  )

  link_test = executable('nearby-link-test',
    service_sources + files('legacy/tests/link_test.vala'),
    dependencies: deps,
    link_with: helpers,
    include_directories: include_directories('legacy/src'),
    vala_args: vala_args,
  )
  test('nearby-link', find_program('dbus-run-session'),
    args: ['--', link_test],
    env: ['TMPDIR=' + meson.current_build_dir()],
  )

  foreach answer : ['accept', 'decline']
    test('nearby-collab-internet-' + answer, find_program('python3'),
      args: [files('tests/collab_internet.py'), nearby_exe, '', answer],
      env: ['TMPDIR=' + meson.current_build_dir()],
      timeout: 180,
      is_parallel: false,
    )
  endforeach
elif foundation_binary == ''
  foundationc = find_program('foundationc')
  run_command('foundation', 'package', 'prepare', meson.current_source_dir() / 'nearby', check: true)
  custom_target('singularity-nearby',
    output: 'singularity-nearby',
    command: [foundationc, 'build', meson.current_source_dir() / 'nearby',
              '--backend', 'llvm', '-o', '@OUTPUT@'],
    build_always_stale: true,
    build_by_default: true,
    install: true,
    install_dir: get_option('libexecdir')
  )
else
  install_data(foundation_binary,
    rename: 'singularity-nearby',
    install_mode: 'rwxr-xr-x',
    install_dir: get_option('libexecdir')
  )
endif

install_conf = configuration_data()
install_conf.set('DEFAULT_RELAY', default_relay)
install_conf.set('SYSCONFDIR', get_option('prefix') / get_option('sysconfdir'))
configure_file(
  input: 'data/install.conf.in',
  output: 'install.conf',
  configuration: install_conf,
  install: true,
  install_dir: get_option('datadir') / 'singularity' / 'nearby',
)

service_conf = configuration_data()
service_conf.set('libexecdir', get_option('prefix') / get_option('libexecdir'))
configure_file(
  input: 'data/dev.sinty.Nearby.service.in',
  output: 'dev.sinty.Nearby.service',
  configuration: service_conf,
  install: true,
  install_dir: get_option('datadir') / 'dbus-1' / 'services',
)
if get_option('autostart')
  configure_file(
    input: 'data/dev.sinty.Nearby.desktop.in',
    output: 'dev.sinty.Nearby.desktop',
    configuration: service_conf,
    install: true,
    install_dir: get_option('sysconfdir') / 'xdg' / 'autostart',
    install_tag: 'runtime',
  )
endif
configure_file(
  input: 'data/dev.sinty.Nearby.Join.desktop.in',
  output: 'dev.sinty.Nearby.Join.desktop',
  configuration: service_conf,
  install: true,
  install_dir: get_option('datadir') / 'applications',
)
install_data('data/nearby.conf', install_dir: get_option('sysconfdir') / 'singularity')
install_data('data/nearby.firewall.json', rename: 'nearby.json', install_dir: get_option('datadir') / 'sinty-firewalld' / 'services')
install_data('data/dev.sinty.Collab1.ini', install_dir: get_option('datadir') / 'singularity' / 'capabilities')
