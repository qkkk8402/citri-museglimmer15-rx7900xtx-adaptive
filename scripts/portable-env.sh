sysroot="$(cd "$(dirname "${BASH_SOURCE[0]}")/../sysroot" && pwd)"
export PATH="$sysroot/usr/bin:$PATH"
export LD_LIBRARY_PATH="$sysroot/usr/lib/x86_64-linux-gnu${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export RUBYLIB="$sysroot/usr/lib/ruby/3.3.0:$sysroot/usr/lib/x86_64-linux-gnu/ruby/3.3.0"
