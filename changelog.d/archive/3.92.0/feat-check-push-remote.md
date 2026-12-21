등급: minor

`make check-push` 가 이 호스트에 선언된 원격 Linux 호스트에서 같은 커밋을 검사하고 도장을 가져올 수 있게 된다. 원격이 선언되지 않았거나 실행을 받지 못하면 지금까지처럼 이 호스트에서 돌되, 호스트 큐에는 `check-push` 가 스스로 선다.

### Added

- **원격 실행** — `~/.config/cc-cmds/check-push-remote` 에 `host=<ssh 대상>`(필요하면 `key=`, `dir=`)을 적어 두면, `make check-push` 가 HEAD 를 그 호스트의 레포 사본으로 보내 이 실행의 시험 시간대(`TZ`)와 `scripts/check-push-remote.sh` 머리말에 적힌 설정 변수를 넘겨 `check-push.sh run` 을 돌리고, 통과한 트리의 도장(끝에 `원격=있음` 줄)을 이 레포로 가져온다. 무인 런의 판정 파일도 함께 가져온다. 원격에서 돈 실행은 호스트 큐를 기다리지 않는다.

### Changed

- **`make check-push` 는 호스트 큐 분류에서 빠지고 스스로 줄을 선다** — `.cc-hostq` 가 `make check-push` 를 큐에 넣지 않고, 원격이 받지 않은 실행은 `check-push.sh` 가 큐 엔진을 직접 불러 `CHECK_PUSH_JOBS` 무게로 선다. `make check-items` 와 `check-push.sh` 를 직접 부르는 실행은 그대로다.
- **원격이 받지 않는 실행** — `CHECK_PUSH_BASE` 로 base 를 지정한 실행과 macOS 에서만 도는 절을 지명한 실행은 보내지 않는다. 원격에 닿지 않거나 도중에 연결이 끊긴 실행은 이 호스트에서 다시 돈다.

### Post-install notes

- 대화형 세션에서 `make check-push` 를 포그라운드로 부르면 큐 대기가 그 호출 안에서 일어난다. 대기가 길 수 있으니 백그라운드로 부른다.
