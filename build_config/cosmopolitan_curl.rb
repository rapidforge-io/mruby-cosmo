# Cosmopolitan Libc build configuration for mruby with mruby-curl
# Produces Actually Portable Executables (APE) with HTTP/HTTPS client support
#
# Requirements:
#   1. cosmocc toolchain from https://cosmo.zip/pub/cosmocc/
#   2. Static libraries (libcurl.a, libssl.a, libcrypto.a, libz.a) built with cosmocc
#
# Usage:
#   COSMO_ROOT=/path/to/cosmocc COSMO_SYSROOT=/path/to/sysroot \
#     rake MRUBY_CONFIG=build_config/cosmopolitan_curl.rb

COSMO_ROOT = ENV['COSMO_ROOT'] || File.expand_path('~/cosmocc')
COSMO_SYSROOT = ENV['COSMO_SYSROOT'] || File.expand_path('~/cosmo-sysroot')

unless File.directory?(COSMO_ROOT)
  raise "Cosmopolitan toolchain not found at #{COSMO_ROOT}. Set COSMO_ROOT."
end

unless File.exist?(File.join(COSMO_SYSROOT, 'lib', 'libcurl.a'))
  raise "libcurl.a not found in #{COSMO_SYSROOT}/lib/. Run: ./build.sh deps"
end

unless File.exist?(File.join(COSMO_SYSROOT, 'lib', 'libonig.a'))
  raise "libonig.a not found in #{COSMO_SYSROOT}/lib/. Run: ./build.sh deps"
end

MRuby::Build.new do |conf|
  # C compiler
  conf.cc do |cc|
    cc.command = "#{COSMO_ROOT}/bin/cosmocc"
    cc.flags = %w[-Os -fno-omit-frame-pointer]
    cc.include_paths << "#{COSMO_SYSROOT}/include"
    cc.defines << '_COSMO_SOURCE'
  end

  # C++ compiler
  conf.cxx do |cxx|
    cxx.command = "#{COSMO_ROOT}/bin/cosmoc++"
    cxx.flags = conf.cc.flags.dup
    cxx.include_paths << "#{COSMO_SYSROOT}/include"
  end

  # Linker — static link against curl + TLS + zlib
  conf.linker do |linker|
    linker.command = "#{COSMO_ROOT}/bin/cosmocc"
    linker.flags = %w[-static]
    linker.library_paths << "#{COSMO_SYSROOT}/lib"
    linker.libraries += %w[curl ssl crypto z onig]
  end

  # Archiver
  conf.archiver do |archiver|
    archiver.command = "#{COSMO_ROOT}/bin/cosmoar"
  end

  # APE binaries use .com extension
  conf.exts.executable = '.com'

  # Cosmopolitan POSIX HALs
  conf.gem core: 'hal-posix-io'
  conf.gem core: 'hal-posix-socket'
  conf.gem core: 'hal-posix-dir'

  # Standard library
  conf.gembox 'stdlib'
  conf.gembox 'stdlib-ext'
  conf.gembox 'stdlib-io'
  conf.gembox 'math'
  conf.gembox 'metaprog'

  # Binary tools
  conf.gem core: 'mruby-bin-mrbc'
  conf.gem core: 'mruby-bin-mruby'
  conf.gem core: 'mruby-bin-strip'
  conf.gem core: 'mruby-bin-mirb'
  conf.gem core: 'mruby-bin-debugger'

  # mruby-curl and its dependency mruby-http
  conf.gem github: 'mattn/mruby-http'
  conf.gem github: 'mattn/mruby-curl'

  # JSON support
  conf.gem github: 'mattn/mruby-json'

  # regex
  conf.gem :github => 'mattn/mruby-onig-regexp'

end
