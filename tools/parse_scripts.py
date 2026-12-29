"""gdparse over the scripts named, or over every GDScript file of the client when none is: `python tools/parse_scripts.py [file.gd ...]`.
Their names don't fit on one command line any more (Windows allows 32,767 characters)."""
import sys

from gdtoolkit.parser.__main__ import main

import check

if __name__ == "__main__":
    sys.argv[1:] = sys.argv[1:] or check.all_scripts()
    main()
