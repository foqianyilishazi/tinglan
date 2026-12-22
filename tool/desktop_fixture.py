"""Seed and verify a disposable desktop library on GitHub-hosted runners."""
import hashlib
import io
import os
from pathlib import Path
import sqlite3
import sys
import wave


def check(condition, message):
    if not condition:
        raise RuntimeError(message)


def fixture(home, stage):
    audio = io.BytesIO()
    with wave.open(audio, 'wb') as wav:
        wav.setparams((1, 2, 8000, 0, 'NONE', 'not compressed'))
        wav.writeframes(bytes(16000))
    data = audio.getvalue()
    song = hashlib.sha256(data).hexdigest() + '.wav'
    media = home / 'music' / song
    cache = home / 'cache'
    path = home / 'library.sqlite'
    check(path.is_file(), 'Missing original library')
    db = sqlite3.connect(path.as_uri() + '?mode=rw', uri=True)
    try:
        if stage == 'seed':
            check(not db.execute('SELECT 1 FROM tracks LIMIT 1').fetchone(), 'Not empty')
            with media.open('xb') as out:
                out.write(data)
            with db:
                db.execute('INSERT INTO tracks(id,title,artist,favorite) VALUES(?,?,?,1)',
                           (song, '试听', 'CI'))
                db.execute("INSERT INTO playlists VALUES(1,'升级测试')")
                db.execute("INSERT INTO playlist_tracks VALUES(1,'local',?,0)", (song,))
                db.execute("INSERT OR REPLACE INTO settings VALUES('pref.language','en_US')")
            # Library.open must recreate this directory after upgrading.
            cache.rename(home / 'previous-cache')
        if stage == 'installed':
            check(not cache.exists(), 'Installer created cache before app startup')
        if stage == 'started':
            check(cache.is_dir(), 'New app did not open original library')
        check(db.execute('PRAGMA integrity_check').fetchall() == [('ok',)], 'Corrupt DB')
        check(not db.execute('PRAGMA foreign_key_check').fetchall(), 'Broken links')
        row = db.execute('''SELECT p.name,t.id,t.title,t.favorite,pt.position
            FROM playlists p JOIN playlist_tracks pt ON p.id=pt.playlistId
            JOIN tracks t ON t.id=pt.trackId WHERE pt.source='local' ''').fetchall()
        check(row == [('升级测试', song, '试听', 1, 0)], 'Playlist or favorite lost')
        check(db.execute("SELECT value FROM settings WHERE name='pref.language'").fetchone()
              == ('en_US',), 'Language setting lost')
        check(media.read_bytes() == data, 'Audio changed')
        print('Library verified:', stage)
    finally:
        db.close()


if __name__ == '__main__':
    check(os.getenv('GITHUB_ACTIONS') == 'true' and os.getenv('RUNNER_ENVIRONMENT') == 'github-hosted',
          'Only for disposable GitHub-hosted runners')
    root = Path(os.environ['APPDATA']) if os.name == 'nt' else Path(os.environ['XDG_DATA_HOME'])
    stage = sys.argv[1]
    paths = list(root.rglob('library.sqlite'))
    if stage == 'clean':
        check(not paths, 'Existing library on runner')
    else:
        check(len(paths) == 1, 'Expected one library')
        marker = Path(os.environ['RUNNER_TEMP']) / 'fixture-home.txt'
        if stage == 'seed':
            marker.write_text(str(paths[0].parent), encoding='utf8')
        home = Path(marker.read_text(encoding='utf8'))
        check(paths[0].parent == home, 'Data directory changed')
        fixture(home, stage)
