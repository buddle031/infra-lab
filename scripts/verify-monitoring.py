from argparse import ArgumentParser
from base64 import b64encode
import json
from pathlib import Path
from time import monotonic, sleep
from urllib.parse import urlencode
from urllib.request import Request, urlopen


PROMETHEUS = 'http://127.0.0.1:9090'
GRAFANA = 'http://127.0.0.1:3000'


def read_json(url, authorization=None):
    request = Request(url)
    if authorization is not None:
        request.add_header('Authorization', authorization)
    with urlopen(request, timeout=5) as response:
        return json.load(response)


def query(expression):
    payload = read_json(f'{PROMETHEUS}/api/v1/query?' + urlencode({'query': expression}))
    if payload['status'] != 'success':
        raise RuntimeError(f'Prometheus query failed: {expression}')
    return payload['data']['result']


def to_number(rows):
    return float(rows[0]['value'][1]) if len(rows) == 1 else None


def wait_for_http(status, firing, timeout):
    expires = monotonic() + timeout
    while monotonic() < expires:
        observed = to_number(query('infra_lab_http_probe_status'))
        success = to_number(query('infra_lab_http_probe_up'))
        alerts = read_json(f'{PROMETHEUS}/api/v1/alerts')['data']['alerts']
        http_alerts = [alert['state'] for alert in alerts
                       if alert['labels'].get('alertname') == 'LabHttpProbeFailed']
        expected_up = 0 if firing else 1
        correct_alerts = 'firing' in http_alerts if firing else not http_alerts
        if observed == status and success == expected_up and correct_alerts:
            print(f'http_status={status} probe_up={expected_up} alert={"firing" if firing else "clear"}')
            return
        sleep(2)
    raise RuntimeError(f'Expected HTTP probe status {status} and firing={firing}')


def verify_baseline(timeout):
    deadline = monotonic() + timeout
    while monotonic() < deadline:
        targets = query('up{job="node"}')
        up = {row['metric']['lab_node'] for row in targets if row['value'][1] == '1'}
        if up == {'lab-mgmt', 'lab-web', 'lab-db'}:
            break
        sleep(2)
    else:
        raise RuntimeError('Not all three Node Exporter targets are up')
    print('node_targets_up=' + ','.join(sorted(up)))

    metrics = [
        'node_cpu_seconds_total{mode="idle"}',
        'node_memory_MemAvailable_bytes',
        'node_filesystem_avail_bytes{mountpoint="/"}',
        'node_network_receive_bytes_total{device="eth1"}',
    ]
    for expression in metrics:
        nodes = {row['metric']['lab_node'] for row in query(expression)}
        if nodes != up:
            raise RuntimeError(f'Missing system series: {expression}')
        print(f'metric={expression} node_count={len(nodes)}')

    storage = query('node_filesystem_avail_bytes{lab_node="lab-db",mountpoint="/srv/infra-lab"}')
    if to_number(storage) is None:
        raise RuntimeError('RAID-backed filesystem metric is missing')
    print('db_xfs_metric=present')

    password = Path.home().joinpath('.local/share/infra-lab/grafana-admin.secret').read_text().strip()
    credential = b64encode(f'admin:{password}'.encode()).decode()
    auth = f'Basic {credential}'
    dashboard = read_json(f'{GRAFANA}/api/dashboards/uid/infra-lab-nodes', auth)['dashboard']
    if len(dashboard['panels']) != 5:
        raise RuntimeError('Grafana dashboard panels are incomplete')
    datasource = read_json(f'{GRAFANA}/api/datasources/uid/infra-lab-prometheus/health', auth)
    if datasource['status'] != 'OK':
        raise RuntimeError('Grafana cannot query the Prometheus data source')
    print(f'grafana_dashboard={dashboard["title"]} panels=5 datasource=OK')
    wait_for_http(status=404, firing=False, timeout=timeout)


def main():
    parser = ArgumentParser()
    parser.add_argument('mode', choices=['baseline', 'incident', 'recovered'])
    parser.add_argument('--timeout', type=int, default=75)
    args = parser.parse_args()
    if args.mode == 'baseline':
        verify_baseline(args.timeout)
    else:
        is_incident = args.mode == 'incident'
        wait_for_http(status=502 if is_incident else 404, firing=is_incident, timeout=args.timeout)


if __name__ == '__main__':
    main()
