"""Offline playback soak measurements. No device access or audio recording."""
import argparse
import json
import math
from pathlib import Path
import re
import subprocess
import sys
import wave

TARGET = 8 * 3600
MAX_GAP = 31 * 60
EVENTS = ('silence', 'stall', 'restart', 'crash', 'pause', 'disconnect')


def version():
    text = (Path(__file__).resolve().parents[1] / 'pubspec.yaml').read_text(encoding='utf-8')
    return re.search(r'^version: (\d+\.\d+\.\d+\+\d+)$', text, re.M)[1]


def template():
    return {'version': version(), 'source': None, 'platform': None, 'memory_metric': None,
            'events': [], 'samples': [dict(elapsed_s=None, battery_pct=None, memory_mib=None,
                                           playing=None, charging=None) for _ in range(17)]}


def generate(folder):
    folder.mkdir()
    (folder / 'session.json').write_text(json.dumps(template(), indent=2) + '\n', encoding='utf-8')
    subprocess.run(['ffmpeg', '-nostdin', '-v', 'error', '-n', '-f', 'lavfi', '-i',
                    'sine=frequency=440:sample_rate=48000:duration=60', '-af', 'volume=0.1',
                    '-c:a', 'pcm_s16le', str((folder / 'loop.wav').resolve())], check=True)


def scan(path):
    with wave.open(str(path), 'rb') as wav:
        rate, frames = wav.getframerate(), wav.getnframes()
        if (wav.getnchannels() != 1 or wav.getsampwidth() != 2 or wav.getcomptype() != 'NONE'
                or not 8000 <= rate <= 48000 or not frames):
            raise ValueError('需要非空的单声道、16 位 PCM WAV，采样率 8–48 kHz')
    # Force a local WAV demuxer, not a playlist or URL. Count decoded samples, not header duration.
    proc = subprocess.run(['ffmpeg', '-nostdin', '-hide_banner', '-nostats', '-xerror',
                           '-protocol_whitelist', 'file', '-f', 'wav', '-i', str(path.resolve()),
                           '-af', 'silencedetect=n=-55dB:d=0.1,astats=measure_perchannel=none:measure_overall=Number_of_samples',
                           '-f', 'null', '-'], stderr=subprocess.PIPE, text=True, errors='replace')
    counts = re.findall(r'Number of samples: (\d+)\s*$', proc.stderr, re.M)
    if proc.returncode or counts != [str(frames)]:
        raise ValueError('回录解码失败、帧数不符或 FFmpeg 不支持样本计数')
    starts = re.findall(r'silence_start: (\S+)', proc.stderr)
    durations = re.findall(r'silence_duration: (\S+)', proc.stderr)
    if len(starts) != len(durations):
        raise ValueError('静音检测结果不完整')
    return {'duration_s': frames / rate, 'silence_count': len(starts),
            'silence_total_s': round(sum(map(float, durations)), 4),
            'first_silences': [{'at_s': float(t), 'duration_s': float(d)}
                               for t, d in zip(starts[:20], durations[:20])]}


def number(value, low, high):
    return type(value) in (int, float) and low <= value <= high and math.isfinite(value)


def validate(data):
    if not isinstance(data, dict) or data.get('version') != version():
        raise ValueError('记录版本与当前项目不一致')
    if (data.get('source') not in ('device', 'synthetic') or
            data.get('platform') not in ('android', 'ios', 'macos', 'windows', 'linux') or
            data.get('memory_metric') not in ('pss', 'rss', 'footprint')):
        raise ValueError('请确认 source、platform 和 memory_metric')
    samples, events = data.get('samples'), data.get('events')
    if not isinstance(samples, list) or not 2 <= len(samples) <= 10000 or not isinstance(events, list):
        raise ValueError('需要至少两条采样和事件列表')
    gaps = []
    for i, s in enumerate(samples):
        if (not isinstance(s, dict) or type(s.get('elapsed_s')) is not int or not 0 <= s['elapsed_s'] <= 86400
                or not number(s.get('memory_mib'), 0.01, 1e7) or not number(s.get('battery_pct'), 0, 100)
                or type(s.get('playing')) is not bool or type(s.get('charging')) is not bool):
            raise ValueError(f'第 {i+1} 条采样缺失或无效')
        if i:
            gaps.append(s['elapsed_s'] - samples[i-1]['elapsed_s'])
    end = samples[-1]['elapsed_s']
    if samples[0]['elapsed_s'] != 0 or min(gaps) <= 0:
        raise ValueError('采样时间须从 0 秒开始并严格递增')
    for event in events:
        if (not isinstance(event, dict) or event.get('kind') not in EVENTS or
                not number(event.get('at_s'), 0, end)):
            raise ValueError('中断事件类型或时间无效')
    return samples, events, gaps, end


def report(data, capture):
    samples, events, gaps, end = validate(data)
    audio = scan(capture)
    issues = []
    if end < TARGET or audio['duration_s'] < TARGET:
        issues.append('采样或回录不足 8 小时')
    if abs(audio['duration_s'] - end) > 60:
        issues.append('回录与采样时长相差超过 60 秒')
    if max(gaps) > MAX_GAP:
        issues.append('采样间隔超过 31 分钟')
    if not all(s['playing'] for s in samples):
        issues.append('存在未播放的采样点')
    if events or audio['silence_count']:
        issues.append('存在手工记录的异常或数字静音')
    battery = [s['battery_pct'] for s in samples]
    memory = [s['memory_mib'] for s in samples]
    drain = None
    if any(s['charging'] for s in samples) or any(a < b for a, b in zip(battery, battery[1:])):
        issues.append('存在充电或电量回升，不能估算耗电率')
    else:
        drain = round((battery[0] - battery[-1]) * 3600 / end, 3)
    return {'version': version(), 'source': data['source'], 'platform': data['platform'],
            'sample_count': len(samples), 'duration_s': end, 'max_gap_s': max(gaps),
            'memory_metric': data['memory_metric'], 'peak_mib': max(memory),
            'change_mib': round(memory[-1] - memory[0], 2), 'battery_points_per_hour': drain,
            'event_count': len(events), 'audio': audio, 'issues': issues,
            'scope': '仅统计采样和回录，不证明实际播放内容、内存无泄漏或真机验收通过'}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='action', required=True)
    sub.add_parser('init').add_argument('folder', type=Path)
    analyze = sub.add_parser('analyze')
    analyze.add_argument('session', type=Path)
    analyze.add_argument('capture', type=Path)
    args = parser.parse_args()
    try:
        if args.action == 'init':
            generate(args.folder)
            return 0
        if args.session.stat().st_size > 2_000_000:
            raise ValueError('采样文件超过 2 MB')
        data = json.loads(args.session.read_text(encoding='utf-8'))
        result = report(data, args.capture)
        print(json.dumps(result, ensure_ascii=False, indent=2, allow_nan=False))
        return 1 if result['issues'] else 0
    except (OSError, EOFError, ValueError, wave.Error, subprocess.CalledProcessError) as error:
        parser.error(str(error))


if __name__ == '__main__':
    sys.exit(main())
