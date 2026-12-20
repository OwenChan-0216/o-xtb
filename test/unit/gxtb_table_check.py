"""Check every compiled P1 entry against the pinned Rust table stream, without Rust."""
import array
import hashlib
from pathlib import Path
import subprocess
import sys
import tempfile

# Independently exported by src/gxtb/tools/verify.py at axtb 296b286.
EXPECTED = 'dbb20b332cff58b115b37bb37a2c9af82882bd15e0843576583d91d9bb13ddac'
with tempfile.TemporaryDirectory() as work:
    subprocess.run([Path(sys.argv[1]).resolve()], cwd=work, check=True)
    values = (Path(work) / 'values').read_bytes()
if sys.byteorder == 'big':
    words = array.array('Q', values)
    words.byteswap()
    values = words.tobytes()
actual = hashlib.sha256(values).hexdigest()
if len(values) != 59810 * 8 or actual != EXPECTED:
    sys.exit(f'g-xTB parameter drift: {len(values)} bytes, sha256 {actual}; '
             'compare against axtb with src/gxtb/tools/verify.py')
