# CLAUDE.md

이 파일은 이 저장소에서 작업하는 Claude Code(claude.ai/code)를 위한 안내입니다.

## 프로젝트 개요

MDT(Manufacturing Digital Twin) Instance Manager — Asset Administration Shell(AAS) 기반 디지털 트윈
인스턴스("MDT Instance")의 등록·실행·관리를 담당하는 Spring Boot 서버이다. ETRI에서 개발하였다.
group은 `etri`, 루트 패키지는 `mdt`이다.

## 기술 스택

- **언어/런타임**: Java 21 (UTF-8 인코딩)
- **프레임워크**: Spring Boot 3.5.4 (web, data-jpa, validation, devtools)
- **빌드**: Gradle (`org.springframework.boot`, `io.spring.dependency-management` 플러그인)
- **영속화**: JPA / Hibernate, PostgreSQL 전용(컬럼 타입 `bytea`·`jsonb`, 고유 제약 위반 SQLState `23505`에 의존). MariaDB는 지원하지 않는다.
- **API 문서**: springdoc-openapi (Swagger UI)
- **실행 백엔드 연동**: Docker(`org.mandas:docker-client` + Jersey).
- **메시징**: Eclipse Paho MQTT
- **HTTP 클라이언트**: OkHttp
- **유틸**: Lombok, JSR305(`@Nullable` 등, compileOnly)

## 빌드 / 실행 명령

```bash
# 빌드 (버전은 환경변수로 주입; 미지정 시 "unknown")
export MDT_BUILD_VERSION=1.3.0
gradle bootJar             # build/libs/mdt-manager-<version>-all.jar 생성 (gradle wrapper는 없다)

gradle build               # 전체 빌드 + 테스트
gradle :test --rerun -x :utils:test -x :mdt-client:test   # 이 프로젝트의 테스트만

# 실행
java -jar build/libs/mdt-manager-<version>-all.jar

# Docker 이미지 (MDT_HOME, MDT_BUILD_VERSION 필요)
cd docker && ./build_image.sh --tag <VERSION>

# 레지스트리 없이 다른 서버로 이미지 옮기기 (docker/README.md 7장)
cd docker && ./save_docker_images.sh -o mdt.tar.gz mdt-manager:<VERSION> postgres:16   # <이미지>:<버전> 여러 개 → tar.gz 하나
./load_docker_images.sh mdt.tar.gz                                                        # 대상 서버에서
```

- 버전: `build.gradle`의 `version`은 `MDT_BUILD_VERSION` 환경변수에서 읽는다.
- 의존 버전들은 version catalog `../mdt-client/gradle/libs.versions.toml`(`settings.gradle`에서 `libs`로 등록)에서 관리한다. Spring Boot가 관리하는 의존(예: H2, Jersey)은 버전을 적지 않는다.

## 테스트

`src/test/java`의 JUnit 5 테스트. 실행 중인 DB·MQTT·Docker 없이 돈다.

- JPA: `@DataJpaTest` + H2(`MODE=PostgreSQL`, `testRuntimeOnly 'com.h2database:h2'`). 트랜잭션 밖에서만 드러나는 결함은 `@Transactional(propagation = NOT_SUPPORTED)`로 시험한다(`ExternalInstanceManagerRegistrationTest`).
- 컨트롤러: `MockMvcBuilders.standaloneSetup` + Mockito로 매니저를 흉내 내고 `ReflectionTestUtils`로 `m_instanceManager`를 넣는다. 예외 응답은 advice를 함께 등록한다(`MDTInstanceManagerExceptionAdvice`, `MDTExceptionAdvice`).
- JAR 실행기: 실제 `sh`/`sleep`/`java` 프로세스로 종료·남은 프로세스 정리·통지 순서를 확인한다(Linux/macOS).

## 멀티 프로젝트 의존성 (중요)

`settings.gradle`에 따라 이 프로젝트는 **형제 디렉토리의 다른 Gradle 프로젝트에 의존**한다:

- `:utils` → `../../common/utils`
- `:mdt-client` → `../mdt-client`

따라서 빌드하려면 이 저장소뿐 아니라 위 경로의 프로젝트들도 함께 존재해야 한다.

## 코드 구조

진입점은 [MDTInstanceApplication](src/main/java/mdt/MDTInstanceApplication.java) (`@SpringBootApplication`,
`@ConfigurationPropertiesScan("mdt")`). 기동 후 `auto-start`가 켜져 있으면 등록된 인스턴스를 자동 시작한다(`jar` 백엔드만, 동시 시작 수 `min(5, executor.startConcurrency)`).

- `mdt/controller/` — REST 컨트롤러. 진입 컨트롤러는 [MDTInstanceManagerController](src/main/java/mdt/controller/MDTInstanceManagerController.java) (`/instance-manager`). 레지스트리 컨트롤러(`JpaShellRegistryController`, `JpaSubmodelRegistryController`), 예외 처리(`MDTExceptionAdvice`) 포함.
  - [MDTListCandidatesController](src/main/java/mdt/controller/MDTListCandidatesController.java) (`/list`) — mdt-cli bash 자동 완성용 후보 목록(`text/plain`, 줄마다 하나). `/list/ids/{type}`, `/parameters`, `/operations`, `/arguments`, `/submodels`, `/timeseries`, `/elements`와, MDT 참조식 앞부분을 받아 참조식 전체를 후보로 돌려주는 `/list/expr?prefix=`가 있다.
  - `/list/expr`의 규칙은 [ExpressionCompleter](src/main/java/mdt/controller/ExpressionCompleter.java)에 있다: `param:`, `oparg:`, `opvar:`, `timeseries:`, `submodel:id=`, `<inst>:<sm>:<path>`를 단계별로 완성한다. 다음 단계가 있는 후보는 `:`/`.`/`[`로 끝나고, `ID`가 아닌 이름은 따옴표로 감싸며, `*`·정수 인덱스는 내지 않고, 최대 500개다. 식별자는 DB 정보로(정지한 인스턴스 포함), element 경로는 실행 중인 인스턴스에서만 만든다. 해석할 수 없는 입력과 조회 실패는 200 + 빈 목록이다. 데이터 조회는 `ExpressionCompleter.Source`(컨트롤러의 `InstanceManagerSource`)를 거치므로 [ExpressionCompleterTest](src/test/java/mdt/controller/ExpressionCompleterTest.java)처럼 DB 없이 시험한다. element 경로 완성은 `/elements`와 같이 [SubmodelElementCandidates](src/main/java/mdt/controller/SubmodelElementCandidates.java)를 쓴다.
- `mdt/instance/` — 인스턴스 추상화(`AbstractInstance`, `AbstractJpaInstanceManager`)와 실행 백엔드별 구현:
  - `jar/` — 로컬 JAR 프로세스. Python `uv` 연동(`PythonUvProjects`).
  - `docker/` — Docker 컨테이너.
  - `external/` — 외부에서 구동되는 인스턴스.
  - `jpa/` — JPA 엔티티/리포지토리(InstanceDescriptor, Submodel/Operation/Parameter Descriptor).
  - `MDTInstanceManagerConfiguration` — `instance-manager.*` 설정 바인딩.
  - `MDTInstanceStatusMqttPublisher`, `MqttConfiguration` — 상태 MQTT 발행.
- `mdt/exector/jar/` — JAR 인스턴스 실행기(`JarInstanceExecutor`, 리스너 등).
- **AAS 연산 취소 엔드포인트 주소** — `JpaInstanceDescriptor.operationControlEndpoint`(컬럼 `operation_control_endpoint`, `ddl-auto: update`로 추가됨) → `InstanceDescriptor.operationControlEndpoint`. RUNNING일 때만 값이 있다: `AbstractJpaInstanceManager.transitionStatus(id, status, endpoint, opControl)`이 RUNNING에서만 기록하고 다른 상태에서는 지우며(3인자 판은 `null`을 넘긴다), `resetAll`/`compareAndSetStatus`도 지운다. 출처는 백엔드마다 다르다. `jar`: mdt-instance가 시작 마커보다 먼저 찍는 `[***OPCONTROL***] MDTInstance operation control: <주소>` 줄을, 마커를 찾은 뒤 `JarInstanceExecutor.findOperationControlEndpoint`가 stdout 로그에서 읽는다(두 마커는 겹치면 안 된다 — `SentinelFinder`는 `[***MARKER***]`만 찾는다). `external`: `POST /registry/{id}?operationControlEndpoint=…`(본문은 그대로 평문 저장소 주소라 예전 인스턴스와 호환). `docker`: 미지원.
- `mdt/registry/` — 파일 기반 캐싱 레지스트리 구현. 현재 어디서도 쓰지 않는다. 실제 레지스트리 API는 `JpaShellRegistryController`, `JpaSubmodelRegistryController`다.
- `mdt/repository/` — JPA 리포지토리 묶음 `Repositories`만 쓰인다. 나머지(파일 기반 리포지토리, 인메모리 Shell 서비스)는 쓰이지 않는다.

## 설정

- Spring 설정 prefix는 `instance-manager`이며 [MDTInstanceManagerConfiguration](src/main/java/mdt/instance/MDTInstanceManagerConfiguration.java)에 바인딩된다 (`type`, `mdt-url`, `home-dir`, `instances-dir`, `bundles-dir`, `global-config-file`, `instance-endpoint-format`, `auto-start`).
- `type`은 실행 백엔드를 결정한다: `jar` / `docker` / `external`.
- DB 등 인스턴스 공유 전역 설정은 `mdt_global_config.json`(및 `_postgresql` 변형)에 둔다. 이 파일은 접속 비밀번호를 포함하므로 커밋 대상이 아니다.
- `mdt_cert.p12`(인증서)도 비밀 정보이므로 커밋하지 않는다.

## 규약

- 새 코드는 주변 코드의 스타일을 따른다. 필드는 `m_` prefix를 사용하는 경우가 있다(예: `MDTInstanceManagerConfiguration`).
- 작성자 표기(`@author Kang-Woo Lee (ETRI)`)와 한글 주석이 혼재한다. 기존 파일 수정 시 해당 관례를 유지한다.
- `commons-logging`은 전역 제외되어 있다.
