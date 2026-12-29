# 서버와 네트워크 구성

## 자동화 환경

Vagrant로 각 VM에 NAT와 VirtualBox 내부망 어댑터 연결. NetworkManager에서 `eth0`은 NAT 기본 경로, `eth1`은 게이트웨이 없는 `192.168.77.0/24` 고정 주소로 설정. 부트스트랩과 Ansible 공통 역할에서 동일한 네트워크 설정 스크립트 사용. [Vagrantfile](../../vagrant/Vagrantfile) · [공통 역할](../../ansible/roles/common/tasks/main.yml)

| 프로필 | VM 등록명 접두사 | VirtualBox 내부망 | Windows 루프백 SSH 포트 (WEB / DB / 관리) |
| --- | --- | --- | --- |
| `primary` | `auto-lab-` | `infra-lab-auto` | `22711 / 22712 / 22713` |
| `rebuild` | `rebuild-lab-` | `infra-lab-rebuild` | `22811 / 22812 / 22813` |

두 프로필 모두 WEB `.11`, DB `.12`, 관리 `.13` 사용. Vagrant 상태 디렉터리와 내부망은 프로필별 분리.

| 출발지 | 목적지 | 설정과 검증 범위 |
| --- | --- | --- |
| Windows 호스트 | 세 VM의 SSH | `127.0.0.1` NAT 포워딩 및 Vagrant 초기 키 사용 |
| 관리 `.13` | WEB·DB `22/tcp` | `labadmin` 공개키에 출발지 제한 적용. Ansible 호스트 키 검증과 별도 sudo 암호 사용. SSH 포트는 public 영역에서 허용 |
| 관리 `.13` | WEB `.11:80` | Nginx 내부 IP 리스너에 관리 IP만 허용하는 rich rule 적용 |
| WEB 내부 | Tomcat `127.0.0.1:8080` | Nginx에서 루프백으로 전달. 관리 VM에서 WEB `8080` 직접 연결 실패 확인 |
| WEB `.11` | DB `.12:3306` | DB 내부 IP에서 수신. WEB IP만 허용하는 rich rule 적용 및 관리 VM의 직접 연결 실패 확인 |
| 관리 `.13` | WEB·DB `9100/tcp` | 워커 Node Exporter는 관리 IP에서 접근 허용. DB에서 WEB 수집 포트 연결 실패 확인. 관리 VM의 Node Exporter·Prometheus·Grafana는 루프백 `9100`·`9090`·`3000`에서 수신 |

지정 서비스·포트의 포괄 허용 여부 확인 후 런타임·영구 영역에 rich rule 추가. 기존 임의 규칙 제거는 역할의 적용 범위 밖. 접근 검증은 새로 구성한 실습 VM 기준. [접근 제어 구현](../../ansible/roles/service_access/tasks/main.yml) · [접근 검증 증거](../verification.md)
