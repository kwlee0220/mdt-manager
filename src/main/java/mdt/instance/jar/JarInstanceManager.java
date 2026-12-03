package mdt.instance.jar;

import java.io.File;
import java.io.IOException;
import java.time.Duration;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

import org.apache.commons.io.IOExceptionList;
import org.eclipse.digitaltwin.aas4j.v3.model.Environment;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.stereotype.Component;

import com.fasterxml.jackson.core.JsonProcessingException;

import utils.InternalException;
import utils.Throwables;
import utils.io.FileUtils;

import mdt.exector.jar.JarExecutionListener;
import mdt.exector.jar.JarInstanceExecutor;
import mdt.instance.AbstractJpaInstanceManager;
import mdt.instance.JpaInstance;
import mdt.instance.MDTInstanceManagerConfiguration;
import mdt.instance.MqttConfiguration;
import mdt.instance.jpa.JpaInstanceDescriptor;
import mdt.model.AASUtils;
import mdt.model.ModelValidationException;
import mdt.model.ResourceException;
import mdt.model.instance.MDTInstance;
import mdt.model.instance.MDTInstanceManager;
import mdt.model.instance.MDTInstanceManagerException;
import mdt.model.instance.MDTInstanceStatus;
import mdt.repository.Repositories;


/**
 *
 * @author Kang-Woo Lee (ETRI)
 */
@Component
@ConditionalOnProperty(prefix="instance-manager", name = "type", havingValue = "jar")
public class JarInstanceManager extends AbstractJpaInstanceManager<JpaInstance> {
	private static final Logger s_logger = LoggerFactory.getLogger(JarInstanceManager.class);
	private static final String UV_PROJECTS_FILE_NAME = "uv_projects.txt";
	private static final Duration DEFAULT_POLL_INTERVAL = Duration.ofMillis(500);
	private static final Duration DEFAULT_START_TIMEOUT = Duration.ofMinutes(1);
	/** 매니저 기동 시 자동 시작에서 동시에 시작하는 인스턴스 수의 상한. */
	private static final int MAX_AUTO_START_CONCURRENCY = 5;
	
	private final JarInstanceExecutor m_executor;
	private final File m_defaultInstanceJarFile;
	private final int m_startConcurrency;
	
	public JarInstanceManager(MDTInstanceManagerConfiguration mgrConf,
								Repositories repos,
								JarExecutorConfiguration jarExecConf,
								MqttConfiguration mqttConf) throws Exception {
		super(mgrConf, repos, mqttConf);
		setLogger(s_logger);

		m_defaultInstanceJarFile = jarExecConf.getDefaultMDTInstanceJarFile();
		m_startConcurrency = jarExecConf.getStartConcurrency();
		if ( getLogger().isInfoEnabled() ) {
			getLogger().info("use default MDTInstance jar file: {}", m_defaultInstanceJarFile.getAbsolutePath());
		}

		m_executor = new JarInstanceExecutor(mgrConf, jarExecConf);
		m_executor.addExecutionListener(m_execListener);
		
		// 매니저가 비정상 종료되어 남은 인스턴스 프로세스를 먼저 정리한 뒤 상태를 초기화한다(포트 충돌 방지).
		int orphans = m_executor.killOrphanProcesses();
		if ( orphans > 0 ) {
			getLogger().warn("stopped {} orphan MDTInstance process(es) left by a previous run", orphans);
		}
		repos.instances().resetAll();
	}
	
	public JarInstanceExecutor getInstanceExecutor() {
		return m_executor;
	}
	
	@Override
	public void shutdown() {
		m_executor.shutdown();
		super.shutdown();
	}
	
	/**
	 * 등록된 모든 인스턴스를 시작하고, 모두 끝날(시작 완료·실패·제한 시간 초과) 때까지 기다린다.
	 * <p>
	 * 매니저 기동 시 {@code instance-manager.auto-start}가 켜져 있으면 호출된다. 동시에 시작하는
	 * 인스턴스 수는 {@code min(5, executor.startConcurrency)}이다({@code startConcurrency}의 기본값은 5).
	 */
	public void startInstanceAll() {
		int concurrency = Math.max(1, Math.min(MAX_AUTO_START_CONCURRENCY, m_startConcurrency));
		getLogger().info("starting all MDTInstances: concurrency={}", concurrency);
		try ( ExecutorService exector = Executors.newFixedThreadPool(concurrency) ) {
			for ( JpaInstanceDescriptor desc: m_repos.instances().findAll() ) {
				CompletableFuture.runAsync(() -> {
					try {
						JpaInstance inst = getInstance(desc.getInstanceId());
						inst.start(DEFAULT_POLL_INTERVAL, DEFAULT_START_TIMEOUT);
					}
					catch ( Throwable e ) {
						Throwable cause = Throwables.unwrapThrowable(e);
						getLogger().warn("Failed to start JarInstance: id={}, cause={}", desc.getInstanceId(), cause);
					}
				}, exector);
			}
		}
	}

	@Override
	public MDTInstance addInstance(String id, int port, File bundleDir)
		throws ModelValidationException, IOException, MDTInstanceManagerException {
		// 기존 인스턴스의 디렉터리를 지우기 전에 확인한다.
		checkNotRegistered(id);
		try {
			// bundle directory 전체가 해당 instance의 workspace가 되기 때문에
			// instances 디렉토리로 이동시킨다.
			File instDir = getInstanceHomeDir(id);
			FileUtils.deleteDirectory(instDir);
			FileUtils.copyDirectory(bundleDir, instDir);
			
			// mdt-instance-all.jar file이 없는 경우에는 default jar 파일을 사용한다.
			File instanceJarFile = new File(instDir, MDTInstanceManager.MDT_INSTANCE_JAR_FILE_NAME);
			if ( !instanceJarFile.exists() ) {
				File defaultJarFile = m_defaultInstanceJarFile;
				if ( defaultJarFile == null || !defaultJarFile.exists() ) {
					throw new IllegalStateException("No default MDTInstance jar file exists: path=" + defaultJarFile);
				}
				
				FileUtils.copyFile(defaultJarFile, instanceJarFile);
			}
			
			// MDTInstance 디렉토리에 'uv_projects.txt' 파일이 존재하는 경우에는 uv 도구를 사용해
			// Python 가상환경을 생성한다.
			File uvProjectsFile = new File(instDir, JarInstanceManager.UV_PROJECTS_FILE_NAME);
			if ( uvProjectsFile.isFile() ) {
				PythonUvProjects.syncProjectsAll(uvProjectsFile);
			}
			
			JarExecutionArguments args = new JarExecutionArguments();
			args.setJarFile(instanceJarFile.getAbsolutePath());
			args.setPort(port);
			
			File modelFile = FileUtils.path(instDir, MODEL_AASX_NAME);
			if ( !modelFile.canRead() ) {
				modelFile = FileUtils.path(instDir, MODEL_FILE_NAME);
			}
			Environment env = AASUtils.readEnvironment(modelFile);
			String arguments = m_mapper.writeValueAsString(args);
			
			JpaInstanceDescriptor desc = addInstanceDescriptor(id, env, arguments);
			getLogger().info("added JarInstance: id={}, instanceDir={}", desc.getInstanceId(), instDir);
			
			return toInstance(desc);
		}
		catch ( IOExceptionList e) {
			Throwable clause = e.getCause(0);
			throw new IOException("Failed to add MDTInstance: id=" + id + ", cause=" + clause, clause);
		}
		catch ( IOException | ModelValidationException | MDTInstanceManagerException | ResourceException e ) {
			throw e;
		}
		catch ( Throwable e ) {
			Throwable cause = Throwables.unwrapThrowable(e);
			throw new MDTInstanceManagerException("Failed to add MDTInstance: id=" + id, cause);
		}
	}

	@Override
	protected JarInstance toInstance(JpaInstanceDescriptor descriptor) {
		return new JarInstance(this, descriptor);
	}
	
	public JarExecutionArguments parseExecutionArguments(String argsJson) {
		try {
			return m_mapper.readValue(argsJson, JarExecutionArguments.class);
		}
		catch ( JsonProcessingException e ) {
			throw new InternalException("Failed to parse JarExecutionArguments string, cause=" + e, e);
		}
	}
	
	@Override
	public String toString() {
		return String.format("%s[home=%s]", getClass().getSimpleName(), getInstancesDir());
	}

	@Override
	protected void adaptInstanceDescriptor(JpaInstanceDescriptor desc) { }
	
	// 프로세스의 상태 변화에 따라 InstanceDescriptor의 상태를 업데이트하는 모듈
	private final JarExecutionListener m_execListener = new JarExecutionListener() {
		@Override
		public void statusChanged(String id, MDTInstanceStatus status, String endpoint) {
			// RUNNING이면 인스턴스가 알린 취소 엔드포인트 주소도 함께 기록한다(다른 상태에서는 지워진다).
			String opControlEndpoint = (status == MDTInstanceStatus.RUNNING)
										? m_executor.getOperationControlEndpoint(id) : null;
			JarInstanceManager.this.transitionStatus(id, status, endpoint, opControlEndpoint);
		}
		
		@Override
		public void timeoutExpired() { }
	};
}
