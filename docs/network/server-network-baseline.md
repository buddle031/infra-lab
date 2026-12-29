# 서버와 네트워크 구성

## 자동화 환경

Vagrant는 각 VM에 NAT와 VirtualBox 내부망 어댑터를 연결한다. Rocky Linux의 NetworkManager에서 `eth0`은 NAT 기본 경로, `eth1`은 게이트웨이 없는 `192.168.77.0/24` 고정 주소로 설정한다. 사전 부트스트랩과 Ansible 공통 역할이 같은 네트워크 설정 스크립트를 호출한다. [Vagrantfile](../../vagrant/Vagrantfile) · [공통 역할](../../ansible/roles/common/tasks/main.yml)

| 프로필 | VM 등록명 접두사 | VirtualBox 내부망 | Windows 루프백 SSH 포트 (WEB / DB / 관리) |
| --- | --- | --- | --- |
| `primary` | `auto-lab-` | `infra-lab-auto` | `22711 / 22712 / 22713` |
| `rebuild` | `rebuild-lab-` | `infra-lab-rebuild` | `22811 / 22812 / 22813` |

게스트 주소는 두 프로필에서 WEB `.11`, DB `.12`, 관리 `.13`으로 같다. 프로필마다 Vagrant 상태 디렉터리와 내부망이 분리된다.

| 출발지 | 목적지 | 설정과 검증 범위 |
| --- | --- | --- |
| Windows 호스트 | 세 VM의 SSH | `127.0.0.1` NAT 포워딩과 Vagrant 초기 키를 사용한다. |
| 관리 `.13` | WEB·DB `22/tcp` | `labadmin` 공개키에 출발지 제한을 적용했다. Ansible은 호스트 키를 검증하고 sudo는 별도 암호를 사용한다. SSH 포트 자체는 public 영역에 허용된다. |
| 관리 `.13` | WEB `.11:80` | Nginx의 내부 IP 리스너에 관리 IP만 허용하도록 rich rule을 적용했다. |
| WEB 내부 | Tomcat `127.0.0.1:8080` | Nginx가 루프백으로 전달하며, 관리 VM에서 WEB의 `8080`으로 직접 연결하면 실패했다. |
| WEB `.11` | DB `.12:3306` | MariaDB는 DB 내부 IP에서 수신하고 WEB IP만 허용하는 rich rule을 적용했다. 관리 VM에서 직접 연결하면 실패했다. |
| 관리 `.13` | WEB·DB `9100/tcp` | 워커 Node Exporter 수집을 관리 IP에 허용한다. DB에서 WEB의 수집 포트로 연결하면 실패했다. 관리 VM의 Node Exporter·Prometheus·Grafana는 각각 루프백 `9100`, `9090`, `3000`에서 수신한다. |

방화벽 역할은 지정 서비스와 포트의 포괄 허용 여부를 확인하고, 런타임과 영구 영역에 필요한 rich rule을 추가한다. 임의의 기존 rich rule을 제거하는 절차는 포함하지 않으므로 이 문서의 접근 검증 결과는 새로 구성한 실습 VM에서 확인했다. [접근 제어 구현](../../ansible/roles/service_access/tasks/main.yml) · [접근 검증 증거](../verification.md)
