package mdt.exector.jar;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;

import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;

import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;


/**
 * 인스턴스 표준 출력 로그에서 AAS 연산 취소 엔드포인트 주소를 읽는 규칙 테스트.
 */
public class JarInstanceExecutorOperationControlTest {
	@TempDir File m_dir;

	private File log(String content) throws Exception {
		File file = new File(m_dir, "stdout.log");
		Files.writeString(file.toPath(), content, StandardCharsets.UTF_8);
		return file;
	}

	@Test
	public void readsAddressBeforeStartedMarker() throws Exception {
		File file = log("""
				INFO starting...
				[***OPCONTROL***] MDTInstance operation control: https://localhost:19081
				[***MARKER***] MDTInstance started: https://localhost:19051/api/v3.0
				""");
		assertEquals("https://localhost:19081", JarInstanceExecutor.findOperationControlEndpoint(file));
	}

	@Test
	public void lastLineWinsAndMissingLineIsNull() throws Exception {
		assertEquals("https://h:2", JarInstanceExecutor.findOperationControlEndpoint(log(
				"[***OPCONTROL***] MDTInstance operation control: https://h:1\r\n"
				+ "[***OPCONTROL***] MDTInstance operation control: https://h:2\r\n")));
		assertNull(JarInstanceExecutor.findOperationControlEndpoint(
				log("[***MARKER***] MDTInstance started: https://localhost:19051\n")));
		assertNull(JarInstanceExecutor.findOperationControlEndpoint(new File(m_dir, "missing.log")));
	}

	@Test
	public void markersDoNotOverlap() {
		// 취소 엔드포인트 줄이 시작 마커로 잘못 인식되면 안 된다.
		assertEquals(-1, "[***OPCONTROL***] MDTInstance operation control: x".indexOf(JarInstanceExecutor.STARTED_MARKER));
	}
}
