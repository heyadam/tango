import Foundation
import Testing
import PaperFixtures
import PaperGallery
import PaperModel
@testable import PaperEngine

@Suite struct PhotoWallExampleTests {
    @Test func choosePhotosFillsTheGridInSelectionOrder() throws {
        let example = SampleDocuments.photoWall()
        let runtime = Runtime(document: example.document)
        var request: UUID?
        runtime.previewPhotoSheet = { id, _ in request = id }
        runtime.tick(dt: 0)
        let button = Point2(x: 100, y: 179)
        runtime.send(.touchDown(button))
        runtime.tick(dt: 1 / 60)
        runtime.send(.touchUp(button))
        runtime.tick(dt: 1 / 60)
        let id = try #require(request)
        #expect(runtime.optionsForPhotoRequest(id).multiple)
        let selected = ["library:third", "library:first", "library:second", "library:fourth"]
        runtime.finishPickingPhotos(id, names: selected)
        runtime.advance(seconds: 0.1)
        let grid = try #require(runtime.resolved.find(example.grid))
        #expect(grid.children.map { $0.value(.image).textValue } == selected)
    }
}
