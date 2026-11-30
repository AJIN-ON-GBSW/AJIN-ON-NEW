# GHCR + Docker Compose CD

`main` push의 **CI 전체 성공** 후 CD가 실행됩니다. PR, 다른 브랜치, 수동 CI 실행은 배포하지 않습니다. CI를 다시 실행하면 해당 push의 CD도 재시도할 수 있습니다. CD는 CI의 `head_sha`를 checkout하고 해당 CI 실행에서 검증한 웹 빌드 결과와 JAR를 내려받아 웹/API 이미지를 GHCR에 발행한 뒤 digest로 서버에 배포합니다. 이미지를 만들 때 애플리케이션을 다시 컴파일하거나 Maven/npm 의존성을 다시 받지 않습니다. CI 결과물은 7일 보관하며 만료 후에는 CI 전체를 다시 실행합니다. 배포 시점에 `main`이 더 진행됐으면 이전 커밋은 건너뜁니다.

이미지 이름은 저장소 이름을 소문자로 변환한 `ghcr.io/ajin-on-gbsw/ajin-on-new-web:<commit-sha>`, `ghcr.io/ajin-on-gbsw/ajin-on-new-backend:<commit-sha>`입니다. 현재 빌드 대상은 Linux amd64 서버입니다.

## 서버 최초 준비

Linux amd64, Bash, `tar`, `flock`, Docker Engine, Docker Compose v2.20 이상이 필요합니다. SSH 배포 계정에 Docker 실행 권한과 `/opt/ajin-on/cd` 쓰기 권한을 부여합니다. Docker 권한은 서버 관리자 권한에 해당하므로 전용 계정을 사용합니다. 기존 EC2 모드는 계정의 기존 `sudo -n docker` 권한을 사용합니다.

```sh
sudo install -d -m 750 -o DEPLOY_USER -g DEPLOY_GROUP /opt/ajin-on/cd/releases
```

서버에서 `/opt/ajin-on/cd/.env`를 생성하고 `chmod 600 /opt/ajin-on/cd/.env`를 적용합니다. 다음 값은 예시이며 실제 비밀번호와 도메인으로 바꿉니다. 이 파일은 GitHub나 이미지에 포함하지 않습니다.

```dotenv
POSTGRES_PASSWORD=replace-with-a-long-random-password
ALLOWED_ORIGINS=https://quality.example.com
WEB_PORT=8088
# 외부 AI를 사용할 때만 지정
AJIN_AI_API_KEY=
AJIN_AI_API_MODEL=
AJIN_AI_API_BASE_URL=https://api.openai.com/v1
```

CD는 배포 job의 `GITHUB_TOKEN`을 SSH 표준 입력으로 전달해 해당 실행 동안만 GHCR에 로그인하고, 종료 시 서버의 임시 인증파일을 삭제합니다. 서버에 장기 PAT를 저장하지 않습니다. 배포 job에는 `packages: read`, 발행 job에는 `packages: write` 권한을 부여합니다. 수동 배포에서 비공개 패키지를 읽어야 한다면 별도로 다음과 같이 로그인할 수 있습니다.

```sh
printf '%s' "$GHCR_READ_TOKEN" | docker login ghcr.io -u GHCR_USER --password-stdin
```

웹은 `127.0.0.1:8088`에만 연결됩니다. 서버의 HTTPS 리버스 프록시를 이 주소로 연결하고 사내 VPN/SSO 등 접근 제어를 적용합니다. 현재 앱에는 사용자 인증이 없으며 관리자 스위치는 편집 모드입니다. DB와 API 포트는 호스트에 공개하지 않습니다. HTTPS 프록시의 업로드 제한은 26MB 이상, API 타임아웃은 180초 이상으로 설정합니다.

## GitHub 설정

저장소에 `production` Environment를 만들고 다음 **Environment secrets**를 등록합니다. 자동 배포를 원하면 필수 승인자는 지정하지 않습니다. 필요한 경우 배포 브랜치를 기본 브랜치로 제한합니다.

| Secret | 값 |
| --- | --- |
| `DEPLOY_HOST` | SSH 서버 IPv4 또는 DNS 이름 |
| `DEPLOY_USER` | 전용 SSH 계정 |
| `DEPLOY_PORT` | SSH 포트, 생략하면 `22` |
| `DEPLOY_SSH_KEY` | 해당 계정의 SSH 개인키 전체 |
| `DEPLOY_KNOWN_HOSTS` | 별도 경로로 fingerprint를 검증한 서버의 known_hosts 행. 비표준 포트는 `[host]:port` 형식 |

SSH는 호스트 키 검증을 필수로 수행합니다. 워크플로 실행 중 `ssh-keyscan`으로 신뢰를 자동 생성하지 않습니다. GitHub 호스팅 runner에서 SSH 접속 가능한 네트워크여야 합니다.

이미지 발행은 저장소의 `GITHUB_TOKEN`과 `packages: write`를 사용합니다. 조직의 Actions 패키지 생성 정책을 허용하고, 기존 동일 이름 패키지를 재사용한다면 해당 저장소에 Actions 쓰기 권한을 연결합니다. 앱 비밀번호와 AI 키는 서버 `.env`에서 관리합니다.

## 기존 Amazon Linux 2023 EC2 전환

기존 PostgreSQL 컨테이너와 `/srv/ajin-on/storage`를 유지하는 서버는 `/opt/ajin-on/cd/external-database` 표시 파일을 만듭니다. 이 경우 배포 스크립트는 `compose.ec2.yaml`을 사용하며 DB 컨테이너를 생성하거나 정지하지 않습니다. Docker 전용 네트워크에 기존 PostgreSQL을 `postgres` 별칭으로 연결합니다. 기존 DB의 재시작 정책은 `unless-stopped` 또는 `always`여야 합니다.

이 프로젝트의 기존 systemd/Caddy 설치를 확인한 서버에서는 `prepare-existing-ec2.sh`를 서버로 복사한 뒤 `sudo bash prepare-existing-ec2.sh`로 최초 준비를 수행합니다. 기존 경로를 검증하고 Compose 설치, 네트워크 연결, 서버 내부 환경파일 복사와 백업을 처리합니다. 백업이 완료된 경우 재실행 시 기존 백업을 덮어쓰지 않습니다. 이 스크립트는 기존 설치 전용이며 다른 서버에서 임의로 실행하지 않습니다.

```sh
sudo docker network create ajin-on-database
sudo docker network connect --alias postgres ajin-on-database ajin-on-postgres
```

서버 환경파일은 기존 DB 비밀번호와 Origin을 서버 내부에서 복사하고 다음 설정을 추가합니다. `APP_UID`·`APP_GID`는 기존 업로드 디렉터리 소유자의 숫자 ID를 사용합니다. 기존 파일의 소유권을 변경하지 않습니다.

```dotenv
DATABASE_USERNAME=ajin_on
DATABASE_NETWORK=ajin-on-database
EXISTING_STORAGE_ROOT=/srv/ajin-on/storage
APP_UID=기존_서비스_UID
APP_GID=기존_서비스_GID
```

`t3.small`의 2GB 메모리에 맞춰 새 API 컨테이너는 1GB, JVM 최대 힙은 512MB, 웹 컨테이너는 128MB로 제한합니다. 이미지를 빌드하는 작업은 GitHub runner에서 수행합니다. Amazon Linux에 Compose 플러그인이 없으면 [Docker 공식 설치 절차](https://docs.docker.com/compose/install/linux/)에 따라 x86_64 플러그인과 공개 SHA256 체크섬을 검증해 설치합니다.

최초 전환 전 `/opt/ajin-on/cd/backups/before-cd/`에 `database.dump`, `storage.tar.gz`, 기존 `Caddyfile`을 소유자 전용 권한으로 백업합니다. DB와 파일을 함께 백업하는 동안 기존 API를 잠깐 정지했다가 다시 시작해 일관성을 유지합니다. 기존 8개 화면 상태의 revision·본문 해시도 서버 백업에 기록합니다.

`/opt/ajin-on/cd/activate-existing.pending` 파일이 있으면 새 컨테이너의 상태 확인 후 `activate-existing.sh`를 1회 실행합니다. 이 스크립트는 기존 Caddy의 도메인·HTTPS·접근 인증·보안 헤더를 유지하면서 웹/API 경로를 `127.0.0.1:8088`로 연결합니다. 예상한 기존 경로와 다르면 설정을 변경하지 않고 실패합니다. 새 Caddy 설정 검증과 reload가 성공하면 기존 `ajin-on-api.service`를 정지·비활성화하고 완료 표시를 남깁니다. 이 단계는 `sudo -n` 실행 권한이 필요합니다.

이 서버의 상태/로그 확인에는 아래 명령의 `-f compose.yaml`을 `-f compose.ec2.yaml`로 바꿉니다. 최초 전환에 문제가 생기면 보관한 Caddy 설정을 복원·reload하고 `sudo systemctl enable --now ajin-on-api`로 기존 API를 복구합니다. 이후 버전의 DB 스키마가 달라졌다면 먼저 기존 API와의 호환성을 확인합니다.

## 배포와 실패 처리

CI는 프런트엔드 테스트/타입 검사/빌드, Java 25의 별도 PostgreSQL 통합 테스트, 운영 이미지 빌드와 Compose HTTP 검사를 실행합니다. 컨테이너 검사에는 8개 화면 URL, 평가 도우미, API 프록시, DB 연결과 저장 상태, 실제 파일 업로드·다운로드·삭제가 포함됩니다.

CD는 `/opt/ajin-on/cd/releases/<sha>-<run-id>-<attempt>/`에 Compose 파일, 실행 스크립트와 digest 목록만 전달합니다. 워크플로 동시 실행과 서버 `flock`으로 배포를 직렬화하고, `pull` 성공 후 `up --wait`로 DB/API/웹 상태를 확인합니다. 성공했을 때만 `/opt/ajin-on/cd/current` 심볼릭 링크를 교체합니다. Actions 실행 요약에 커밋과 digest를 기록합니다.

실패하면 Actions를 실패 상태로 종료합니다. 기존 성공 링크는 유지되지만 컨테이너는 일부 교체됐을 수 있습니다. 서버에서 해당 릴리스의 `images.env`, `.env`, `compose.yaml`을 지정해 `docker compose ps`와 `logs`를 확인합니다. API 로그에 요청 데이터가 포함될 수 있으므로 로그를 외부에 공유하기 전에 검토합니다.

```sh
cd /opt/ajin-on/cd/current
docker compose -p ajin-on --env-file /opt/ajin-on/cd/.env --env-file images.env -f compose.yaml ps
docker compose -p ajin-on --env-file /opt/ajin-on/cd/.env --env-file images.env -f compose.yaml logs --tail 100
```

최초 배포 실패로 `current`가 없으면 Actions에 표시된 릴리스 디렉터리에서 같은 명령을 실행합니다. 원인을 해결한 뒤 CI를 재실행합니다. 서버의 남은 이미지나 릴리스는 자동 삭제하지 않습니다.

DB와 업로드는 `ajin-on_postgres-data`, `ajin-on_uploads` 볼륨에 유지됩니다. 배포 전 별도 백업과 복구 절차를 마련합니다. Flyway는 새 버전 시작 시 적용되므로 자동 이미지 롤백은 하지 않습니다. 이전 이미지와 현재 DB 스키마의 호환성을 확인한 뒤 보관한 릴리스에서 `bash deploy.sh`를 실행해 수동 복구합니다. 이 작업도 해당 릴리스의 상태 확인을 거쳐 성공 링크를 갱신합니다. 운영에서 `down --volumes`를 실행하면 데이터가 삭제됩니다.

참고: [GitHub workflow_run](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#workflow_run), [GHCR 인증](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry), [Compose up](https://docs.docker.com/reference/cli/docker/compose/up/).
