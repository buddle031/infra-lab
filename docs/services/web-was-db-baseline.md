# 인프라 구축·운영 절차

관리 VM에서 Nginx에 보낸 요청은 WEB의 Tomcat으로 전달된다. Tomcat의 검증용 JSP가 MariaDB에 합성 행을 저장하고 조회한다. [서비스 설정 예시](../../configs/web-was-db/)와 [전체 Playbook](../../ansible/rebuild.yml)을 함께 사용한다.

## 자동화 재현 절차

### Windows에서 부트스트랩

Windows 11 x86_64, VirtualBox 7.2.22, Vagrant 2.4.9 조합에서 검증했다. Git, PowerShell, Windows OpenSSH의 `ssh`/`scp`, `tar`, 가상화 지원, 외부 저장소 접속이 필요하다. 호스트의 지정 포트와 메모리·디스크 여유를 먼저 확인한다. Vagrant 실행 파일이 PATH에 없으면 스크립트의 `-Vagrant`에 실제 실행 파일 경로를 전달할 수 있다.

새 작업 복사본은 일반 Git 체크아웃으로 준비한다. [`.gitattributes`](../../.gitattributes)는 `.sh` 파일과 확장자 없는 백업·수신·HTTP 프로브 실행 파일에 `text eol=lf`를 적용한다. Windows에서 `core.autocrlf=true`로 체크아웃해도 이 파일들은 LF를 유지한다.

저장소 루트의 PowerShell에서 실행한다. 부트스트랩은 Box에서 VM을 만들고 관리 VM에 `ansible-core` 2.21.0과 실습 파일을 배치한다.

```powershell
.\scripts\bootstrap-ansible.ps1 -Profile rebuild -Start
$sshConfig = 'vagrant/.vagrant/rebuild/infra-lab-ssh.conf'
$diskFile = 'vagrant/.vagrant/rebuild/raid-members.json'
$members = .\scripts\inspect-raid-devices.ps1 -Profile rebuild -RequireBlank
$members
```

JSON의 두 장치가 해당 프로필의 새 실습용 8 GiB VDI이며, OS나 기존 데이터 디스크가 아님을 확인한 뒤 진행한다. 디스크가 이미 초기화된 환경에서 두 번째 실행은 처음 확인한 JSON을 그대로 사용한다.

```powershell
Set-Content -LiteralPath $diskFile -Value $members -Encoding ascii
scp -F $sshConfig $diskFile mgmt:infra-lab/approved-raid-members.json
ssh -F $sshConfig mgmt
```

### 관리 VM에서 배포와 검증

아래 명령은 관리 VM의 Linux 셸에서 실행한다. 스토리지 역할은 DB 데이터 디스크를 초기화할 수 있으므로 대상이 확인된 실습 환경에서 실행한다. 현재 순서는 MariaDB 초기 설정을 적용한 뒤 데이터를 RAID 볼륨으로 이관한다.

```bash
cd ~/infra-lab/ansible
play="$HOME/.local/share/infra-lab/venv/bin/ansible-playbook"
"$play" --syntax-check rebuild.yml
"$play" rebuild.yml -e @../approved-raid-members.json
"$play" rebuild.yml -e @../approved-raid-members.json

cd ~/infra-lab
id="rebuild-$(date -u +%Y%m%d-%H%M%S)"
bash scripts/verify-web-was-db.sh access "$id"
bash scripts/verify-web-was-db.sh roundtrip "$id"
python3 scripts/verify-monitoring.py baseline
```

두 번째 Playbook의 `PLAY RECAP`에서 세 호스트 모두 `changed=0`, `failed=0`, `unreachable=0`인지 확인한다. HTTP 검증은 Nginx `200`, 저장 `201`, 동일 행 조회 `200`, 두 직접 포트 연결 차단을 확인한다. 재기동 후에는 동일한 식별자로 `bash scripts/verify-web-was-db.sh read "$id"`를 실행한다.

### DB 스토리지 구성

DB 전용 8 GiB VDI 두 개로 RAID1 배열을 만들고 LVM 위에 XFS를 구성한다. XFS는 UUID로 영구 마운트하고 MariaDB 데이터 디렉터리는 이 볼륨에서 바인드 마운트한다. MariaDB의 systemd 유닛에는 데이터 경로의 마운트 의존성을 추가한다. [스토리지 설정](../../ansible/roles/storage/tasks/main.yml)

단일 멤버 장애 시험은 배열이 정상일 때 시작했다. 같은 멤버를 제거·재추가하면서 배열 상태, 파일 SHA-256 및 DB 행을 비교했다. [RAID 검증 발췌](../verification.md#raid와-백업-데이터-대조)

### 백업과 복원 확인

DB VM에서 백업 타이머가 매일 02:10 UTC에 `infra_lab` 스키마의 논리 백업을 만들고, 관리 VM 타이머가 02:25 UTC에 SSH로 수신해 SHA-256을 검사한다. 아래 명령은 관리 VM에서 샘플 행을 저장한 직후 별도의 검증으로 실행한다.

```bash
cd ~/infra-lab/ansible
ansible="$HOME/.local/share/infra-lab/venv/bin/ansible"
"$ansible" lab-db -b -m command -a 'systemctl start infra-lab-db-backup.service'
sudo -n systemctl start infra-lab-db-pull.service
"$play" verify-backup.yml -e "lab_probe_id=$id"
```

검증 플레이는 관리 VM 사본을 별도 빈 스키마에 복원하고 원본과 복원본의 행 수, 정렬한 식별자 해시와 지정 행을 비교한다. 백업과 복원 검증 사이에 원본 데이터 변경이 없는 조건에서 비교한다. [전체 검증과 증거](../verification.md)
