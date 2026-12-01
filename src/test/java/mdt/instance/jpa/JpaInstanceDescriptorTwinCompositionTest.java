package mdt.instance.jpa;

import static org.junit.jupiter.api.Assertions.assertEquals;

import java.util.ArrayList;
import java.util.List;

import org.eclipse.digitaltwin.aas4j.v3.model.AssetAdministrationShell;
import org.eclipse.digitaltwin.aas4j.v3.model.AssetKind;
import org.eclipse.digitaltwin.aas4j.v3.model.KeyTypes;
import org.eclipse.digitaltwin.aas4j.v3.model.Reference;
import org.eclipse.digitaltwin.aas4j.v3.model.ReferenceTypes;
import org.eclipse.digitaltwin.aas4j.v3.model.Submodel;
import org.eclipse.digitaltwin.aas4j.v3.model.SubmodelElement;
import org.eclipse.digitaltwin.aas4j.v3.model.impl.DefaultAssetAdministrationShell;
import org.eclipse.digitaltwin.aas4j.v3.model.impl.DefaultAssetInformation;
import org.eclipse.digitaltwin.aas4j.v3.model.impl.DefaultKey;
import org.eclipse.digitaltwin.aas4j.v3.model.impl.DefaultProperty;
import org.eclipse.digitaltwin.aas4j.v3.model.impl.DefaultReference;
import org.eclipse.digitaltwin.aas4j.v3.model.impl.DefaultSubmodel;
import org.eclipse.digitaltwin.aas4j.v3.model.impl.DefaultSubmodelElementCollection;
import org.eclipse.digitaltwin.aas4j.v3.model.impl.DefaultSubmodelElementList;
import org.junit.jupiter.api.Test;

import mdt.model.instance.MDTTwinCompositionDescriptor;
import mdt.model.sm.info.InformationModel;


/**
 * InformationModel의 TwinComposition을 읽어 트윈 구성 기술자를 만드는지 확인한다.
 *
 * @author Kang-Woo Lee (ETRI)
 */
public class JpaInstanceDescriptorTwinCompositionTest {
	@Test
	public void compositionWithoutIdAndTypeUsesInstanceIdAndAssetType() {
		// CompositionID·CompositionType 없이 항목과 의존 관계만 있는 모델 (GShinSung InjectionProcess 형태)
		MDTTwinCompositionDescriptor comp = build(twinComposition(null, null)).getTwinComposition();

		assertEquals("p1", comp.getId());
		assertEquals("Process", comp.getType());
		assertEquals(List.of("m1", "m2", "p1"), comp.getCompositionItems().stream().map(i -> i.getId()).toList());
		assertEquals(2, comp.getCompositionDependencies().size());
		assertEquals("contain", comp.getCompositionDependencies().get(0).getType());
		assertEquals("p1", comp.getCompositionDependencies().get(0).getSourceItem());
		assertEquals("m1", comp.getCompositionDependencies().get(0).getTargetItem());
	}

	@Test
	public void blankIdAndTypeAreTreatedAsAbsent() {
		MDTTwinCompositionDescriptor comp = build(twinComposition(" ", "")).getTwinComposition();

		assertEquals("p1", comp.getId());
		assertEquals("Process", comp.getType());
		assertEquals(2, comp.getCompositionDependencies().size());
	}

	@Test
	public void explicitIdAndTypeAreKept() {
		MDTTwinCompositionDescriptor comp = build(twinComposition("comp-1", "Line")).getTwinComposition();

		assertEquals("comp-1", comp.getId());
		assertEquals("Line", comp.getType());
		assertEquals(3, comp.getCompositionItems().size());
		assertEquals(2, comp.getCompositionDependencies().size());
	}

	@Test
	public void missingTwinCompositionIsEmpty() {
		MDTTwinCompositionDescriptor comp = build(null).getTwinComposition();

		assertEquals("p1", comp.getId());
		assertEquals("Process", comp.getType());
		assertEquals(0, comp.getCompositionItems().size());
		assertEquals(0, comp.getCompositionDependencies().size());
	}

	private static SubmodelElement twinComposition(String compId, String compType) {
		List<SubmodelElement> fields = new ArrayList<>();
		if ( compId != null ) {
			fields.add(property("CompositionID", compId));
		}
		if ( compType != null ) {
			fields.add(property("CompositionType", compType));
		}
		fields.add(new DefaultSubmodelElementList.Builder()
						.idShort("CompositionItems")
						.value(List.of(item("m1"), item("m2"), item("p1")))
						.build());
		fields.add(new DefaultSubmodelElementList.Builder()
						.idShort("CompositionDependencies")
						.value(List.of(dependency("p1", "m1"), dependency("p1", "m2")))
						.build());
		return new DefaultSubmodelElementCollection.Builder().idShort("TwinComposition").value(fields).build();
	}

	private static SubmodelElement item(String id) {
		return new DefaultSubmodelElementCollection.Builder()
					.value(List.of(property("ID", id), property("Reference", "https://example.com/aas/" + id)))
					.build();
	}

	private static SubmodelElement dependency(String source, String target) {
		return new DefaultSubmodelElementCollection.Builder()
					.value(List.of(property("SourceId", source), property("TargetId", target),
									property("DependencyType", "contain")))
					.build();
	}

	private static SubmodelElement property(String idShort, String value) {
		return new DefaultProperty.Builder().idShort(idShort).value(value).build();
	}

	private static JpaInstanceDescriptor build(SubmodelElement twinComposition) {
		AssetAdministrationShell aas = new DefaultAssetAdministrationShell.Builder()
														.id("https://example.com/aas/p1")
														.idShort("p1")
														.assetInformation(new DefaultAssetInformation.Builder()
																			.assetKind(AssetKind.INSTANCE)
																			.globalAssetId("p1-asset")
																			.build())
														.build();
		DefaultSubmodel.Builder info = new DefaultSubmodel.Builder()
											.id("p1/sm/InformationModel")
											.idShort("InformationModel")
											.semanticId(semanticId(InformationModel.SEMANTIC_ID))
											.submodelElements(new DefaultSubmodelElementCollection.Builder()
													.idShort("MDTInfo")
													.value(property("AssetType", "Process"))
													.build());
		if ( twinComposition != null ) {
			info.submodelElements(twinComposition);
		}
		Submodel infoSubmodel = info.build();
		return JpaInstanceDescriptor.build("p1", aas, List.of(infoSubmodel));
	}

	private static Reference semanticId(String id) {
		return new DefaultReference.Builder()
					.type(ReferenceTypes.EXTERNAL_REFERENCE)
					.keys(new DefaultKey.Builder().type(KeyTypes.GLOBAL_REFERENCE).value(id).build())
					.build();
	}
}
