# 인프라 구축·운영 절차

관리 VM의 HTTP 요청을 Nginx에서 WEB의 Tomcat으로 전달. Tomcat의 검증용 JSP에서 MariaDB 합성 행 저장 및 조회. [서비스 설정 예시](../../configs/web-was-db/) · [전체 Playbook](../../ansible/rebuild.yml)

## 자동화 재현 절차

### Windows에서 부트스트랩

- 검증 조합 · Windows 11 x86_64, VirtualBox 7.2.22, Vagrant 2.4.9.
- 사전 준비 · Git, PowerShell, Windows OpenSSH의 `ssh`·`scp`, `tar`, 가상화 지원, 외부 저장소 연결. 지정 포트와 메모리·디스크 여유 확인.
- Vagrant가 PATH에 없는 경우 · `-Vagrant`에 실행 파일 경로 전달.

일반 Git 체크아웃으로 작업 복사본 준비. `.sh` 및 확장자 없는 백업·수신·HTTP 프로브 실행 파일에 `text eol=lf` 적용. Windows의 `core.autocrlf=true`에서도 LF 유지. [`.gitattributes`](../../.gitattributes)

저장소 루트의 PowerShell에서 실행. Rocky Box 기반 VM 생성 후 관리 VM에 `ansible-core` 2.21.0과 실습 파일 배치.

```powershell
.\scripts\bootstrap-ansible.ps1 -Profile rebuild -Start
$sshConfig = 'vagrant/.vagrant/rebuild/infra-lab-ssh.conf'
$diskFile = 'vagrant/.vagrant/rebuild/raid-members.json'
$members = .\scripts\inspect-raid-devices.ps1 -Profile rebuild -RequireBlank
$members
```

실행 전 JSON의 장치 2개를 해당 프로필의 새 실습용 8 GiB VDI와 대조. OS·기존 데이터 디스크는 대상에서 제외. 두 번째 적용에는 처음 확인한 JSON 재사용.

```powershell
Set-Content -LiteralPath $diskFile -Value $members -Encoding ascii
scp -F $sshConfig $diskFile mgmt:infra-lab/approved-raid-members.json
ssh -F $sshConfig mgmt
```

### 관리 VM에서 배포와 검증

관리 VM의 Linux 셸에서 실행. 스토리지 역할에 DB 디스크 초기화 단계가 있으므로 확인한 실습용 디스크만 지정. MariaDB 초기 설정 적용 후 RAID 볼륨으로 데이터 이관.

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

두 번째 `PLAY RECAP`의 통과 기준은 3대 모두 `changed=0`, `failed=0`, `unreachable=0`. HTTP 검증 항목은 Nginx `200`, 저장 `201`, 동일 행 조회 `200`, 직접 포트 2개 연결 차단. 재기동 후 같은 식별자로 `bash scripts/verify-web-was-db.sh read "$id"` 실행.

### DB 스토리지 구성

DB 전용 8 GiB VDI 2개로 RAID1 배열 생성 후 LVM 위에 XFS 구성. XFS는 UUID 기반 영구 마운트, MariaDB 데이터 디렉터리는 바인드 마운트. MariaDB systemd 유닛에 데이터 경로 마운트 의존성 추가. [스토리지 설정](../../ansible/roles/storage/tasks/main.yml)

정상 배열에서 단일 멤버 장애 시험 시작. 동일 멤버 제거·재추가 전후의 배열 상태, 파일 SHA-256, DB 행 비교. [RAID 검증 발췌](../verification.md#raid와-백업-데이터-대조)

### 백업과 복원 확인

DB VM 타이머는 매일 02:10 UTC에 `infra_lab` 논리 백업 생성. 관리 VM 타이머는 02:25 UTC에 SSH 수신 후 SHA-256 검사. 아래 명령은 관리 VM에서 샘플 행 저장 직후 수동 검증에 사용.

```bash
cd ~/infra-lab/ansible
ansible="$HOME/.local/share/infra-lab/venv/bin/ansible"
"$ansible" lab-db -b -m command -a 'systemctl start infra-lab-db-backup.service'
sudo -n systemctl start infra-lab-db-pull.service
"$play" verify-backup.yml -e "lab_probe_id=$id"
```

관리 VM의 사본을 별도 빈 스키마에 복원한 뒤 원본과 복원본의 행 수, 정렬된 식별자 해시, 지정 행 비교. 백업과 복원 검증 사이에 원본 데이터 변경이 없는 조건에서 검증. [전체 검증과 증거](../verification.md)
