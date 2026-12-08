"""Gate of the cron «Отклики: по нажатию» (docs/cases.md): Hermes runs it every few minutes before the turn.
It takes the owner's presses in the case «Отклики» and wakes the model only when there is work — a reply he asked
Vera to file herself («отправь сама») or a text to rewrite («поправь»); otherwise the run costs nothing.
Lives in $HERMES_HOME/scripts (cron scripts must); the case's own logic is ~/vera/vera-otkliki.py."""
import runpy
import sys
from pathlib import Path

sys.argv = ["vera-otkliki.py", "gate"]
runpy.run_path(str(Path.home() / "vera" / "vera-otkliki.py"), run_name="__main__")
