package com.illixion.convolution

import android.app.PendingIntent
import android.content.Intent
import android.os.Bundle
import android.util.Log
import android.view.Surface
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.illixion.convolution.ui.player.PlayerController
import com.illixion.convolution.ui.player.PlayerViewState
import com.illixion.convolution.ui.player.PresentationActions
import com.illixion.convolution.ui.player.SpatialChip
import com.illixion.convolution.ui.player.SpatialControls
import com.illixion.convolution.ui.player.SpatialOverlay
import com.illixion.convolution.ui.player.SpatialSide
import com.illixion.convolution.ui.theme.ConvolutionTheme
import com.meta.spatial.compose.ComposeFeature
import com.meta.spatial.compose.composePanel
import com.meta.spatial.core.*
import com.meta.spatial.isdk.IsdkGrabbable
import com.meta.spatial.isdk.IsdkPanelGrabHandle
import com.meta.spatial.isdk.IsdkPanelDimensions
import com.meta.spatial.isdk.createIsdkComponents
import com.meta.spatial.isdk.updateIsdkComponentProperties
import com.meta.spatial.runtime.ReferenceSpace
import com.meta.spatial.runtime.LayerConfig
import com.meta.spatial.runtime.StereoMode
import com.meta.spatial.toolkit.*
import com.meta.spatial.vr.VRFeature
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.cancel

private const val SCREEN_WIDTH = 2.4f
private const val CHIP_WIDTH = .77f
private const val CHIP_HEIGHT = .2f

/** Passthrough viewing mode. This owns panel placement, never playback. */
class SpatialPlayerActivity : AppSystemActivity(), PlaybackSession.Host {
    private var controller by mutableStateOf<PlayerController?>(null)
    /** Worked out once, by the controls panel; the other panels show the same. */
    private var shown by mutableStateOf<PlayerViewState?>(null)
    private val scope = MainScope()
    private var videoEntity: Entity? = null
    private var chipEntity: Entity? = null
    private var decoderSurface: Surface? = null
    private var poseReported = false
    @Volatile private var placed = false
    @Volatile private var sideWanted = false
    /** What the video panel was built for; a next episode that differs needs another player. */
    private var builtFor = Triple(0, 0, 0)

    override fun registerFeatures(): List<SpatialFeature> = listOf(VRFeature(this),ComposeFeature())

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        if (controllerNow() == null) finish()
    }

    private fun controllerNow(): PlayerController? =
        controller ?: PlaybackSession.current()?.let(::controllerFor)?.also { controller = it }

    private fun controllerFor(session: PlaybackSession): PlayerController =
        PlayerController(this, session, scope, ::sessionChanged)

    /** The next episode plays on the same screen if it fits it, else in the window. */
    private fun sessionChanged() {
        val next = PlaybackSession.current() ?: return returnHome(true)
        if (builtFor != Triple(next.packing(), next.videoWidth(), next.videoHeight())) return returnHome(false)
        shown = null
        controller = controllerFor(next)
        decoderSurface?.takeIf { it.isValid }?.let { next.attach(this,it,null); next.resumeVideo() }
    }

    private val presentation = PresentationActions(
        switchMode = { returnHome(false) },
        leave = { returnHome(true) },
        close = { controller?.session?.close(); returnHome(true) },
        recenter = { placed = false })

    override fun registerPanels(): List<PanelRegistration> {
        val session = controllerNow()?.session ?: return emptyList()
        val aspect = packedAspect(session)
        builtFor = Triple(session.packing(), session.videoWidth(), session.videoHeight())
        return listOf(
            VideoSurfacePanelRegistration(R.id.quest_video,
                surfaceConsumer = { _, surface -> runOnUiThread {
                    decoderSurface = surface
                    controller?.session?.let { it.attach(this,surface,null); it.resumeVideo() }
                    Log.i("ConvolutionPanels","spatial_video_surface_ready")
                } },
                settingsCreator = {
                    MediaPanelSettings(
                        shape = QuadShapeOptions(SCREEN_WIDTH,SCREEN_WIDTH/aspect),
                        display = PixelDisplayOptions(session.videoWidth(),session.videoHeight()),
                        rendering = MediaPanelRenderOptions(stereoMode = when(session.packing()) {
                            1,2 -> StereoMode.LeftRight
                            3,4 -> StereoMode.UpDown
                            else -> StereoMode.None
                        }),
                        style = PanelStyleOptions(R.style.QuestPanelTransparent))
                },
                panelSetup = { panel, entity ->
                    // Bind interaction after the direct surface's SceneObject exists,
                    // so a component change before asynchronous creation is not lost.
                    entity.setComponent(Hittable())
                    panel.createIsdkComponents(entity)
                    panel.updateIsdkComponentProperties(entity)
                }),
            floatingPanel(R.id.quest_controls, 1.6f, .432f, 1000f, 270f, zIndex = 2) {
                val current = controller ?: return@floatingPanel
                val state = current.state()
                SideEffect {
                    shown = state
                    sideWanted = state.panel != null || state.upNext != null
                }
                SpatialControls(state, current, presentation)
            },
            floatingPanel(R.id.quest_side, .576f, .832f, 360f, 520f, zIndex = 3) {
                val current = controller ?: return@floatingPanel
                shown?.let { SpatialSide(it, current) }
            },
            floatingPanel(R.id.quest_chip, CHIP_WIDTH, CHIP_HEIGHT, 480f, 125f, zIndex = 2) {
                val current = controller ?: return@floatingPanel
                shown?.let { SpatialChip(it, current) }
            },
            floatingPanel(R.id.quest_captions, 2.39f, 2.39f/aspect, 1280f, 1280f/aspect, zIndex = 1) {
                val current = controller ?: return@floatingPanel
                shown?.let { SpatialOverlay(it, current) }
            })
    }

    /** A transparent Compose panel of [width] by [height] metres. */
    private fun floatingPanel(id: Int, width: Float, height: Float, widthDp: Float, heightDp: Float, zIndex: Int,
                              content: @Composable () -> Unit) = PanelRegistration(id) {
        config {
            this.width = width; this.height = height
            layoutWidthInDp = widthDp; layoutHeightInDp = heightDp; layoutDpi = 320
            layerConfig = LayerConfig(zIndex = zIndex)
            enableTransparent = true; includeGlass = false; themeResourceId = R.style.QuestPanelTransparent
        }
        composePanel { setContent { ConvolutionTheme { content() } } }
    }

    override fun onSceneReady() {
        super.onSceneReady()
        scene.setReferenceSpace(ReferenceSpace.LOCAL_FLOOR)
        scene.enablePassthrough(true)
        scene.setViewOrigin(0f,0f,0f,0f)
        Log.i("ConvolutionPanels","passthrough_scene_ready")
        val session = controller?.session ?: return
        val height = SCREEN_WIDTH/packedAspect(session)
        val screen = Entity.create(
            Panel(R.id.quest_video),PanelDimensions(Vector2(SCREEN_WIDTH,height)),
            IsdkPanelDimensions(Vector2(SCREEN_WIDTH,height)),Hittable(),Transform(),
            Grabbable(type=GrabbableType.PIVOT_Y),IsdkGrabbable(),IsdkPanelGrabHandle())
        videoEntity = screen
        val controls = Entity.create(Panel(R.id.quest_controls),IsdkPanelDimensions(Vector2(1.6f,.432f)),Hittable(),Transform(),
            Grabbable(type=GrabbableType.PIVOT_Y),IsdkGrabbable(),IsdkPanelGrabHandle())
        val side = Entity.create(Panel(R.id.quest_side),Hittable(),Transform(),Visible(false))
        chipEntity = Entity.create(Panel(R.id.quest_chip),Hittable(),TransformParent(screen),Transform(chipPose(height)))
        Entity.create(Panel(R.id.quest_captions),Hittable(MeshCollision.NoCollision),TransformParent(screen),Transform(Pose(Vector3(0f,0f,-.015f))))
        systemManager.registerSystem(object : SystemBase() {
            private var previousPicture: Pose? = null
            private var grabbed = false
            private var sideShown = false
            override fun execute() {
                val head = Query.where { has(AvatarAttachment.id) }.filter { isLocal() and by(AvatarAttachment.typeData).isEqualTo("head") }.eval().firstOrNull() ?: return
                val listener = head.getComponent<Transform>().transform
                if (!placed && listener.t.y != 0f) {
                    val yaw = listener.q.removePitchAndRoll()
                    screen.setComponent(Transform(Pose(listener.t + yaw * Vector3(0f,.15f,2f),yaw)))
                    controls.setComponent(Transform(Pose(listener.t + yaw * Vector3(0f,-.75f,1.8f),yaw)))
                    previousPicture = screen.getComponent<Transform>().transform.copy()
                    placed = true
                    Log.i("ConvolutionPanels","panels_placed_at_eye_level")
                }
                val picture = screen.getComponent<Transform>().transform
                previousPicture?.let { previous ->
                    if (!picture.isApproximatelyEqual(previous,.0001f,.0001f) && !controls.getComponent<Grabbable>().isGrabbed) {
                        val delta = picture * previous.inverse()
                        controls.setComponent(Transform(delta * controls.getComponent<Transform>().transform))
                    }
                }
                previousPicture = picture.copy()
                // Pickers sit to the right of the controls, turned to the viewer.
                val wanted = sideWanted
                if (wanted) {
                    val base = controls.getComponent<Transform>().transform
                    val at = base.t + base.q * Vector3(1.25f,.25f,-.15f)
                    val away = at - listener.t
                    side.setComponent(Transform(Pose(at,Quaternion.fromDirection(Vector3(away.x,0f,away.z)))))
                }
                if (wanted != sideShown) { sideShown = wanted; side.setComponent(Visible(wanted)) }
                val grabbing = screen.getComponent<Grabbable>().isGrabbed
                if (grabbing != grabbed) { grabbed = grabbing; Log.i("ConvolutionPanels","video_grabbed=$grabbing") }
                if (!poseReported) { poseReported = true; Log.i("ConvolutionPanels","spatial_pose_stream_ready") }
                // Both poses belong to this reference space. Audio integration can
                // consume them without deriving screen placement from UI pixels.
                controller?.session?.spatialPose(System.nanoTime(),
                    floatArrayOf(listener.t.x,listener.t.y,listener.t.z,listener.q.x,listener.q.y,listener.q.z,listener.q.w),
                    floatArrayOf(picture.t.x,picture.t.y,picture.t.z,picture.q.x,picture.q.y,picture.q.z,picture.q.w))
            }
        })
    }

    /** Just above the picture, against its right edge. */
    private fun chipPose(screenHeight: Float) =
        Pose(Vector3((SCREEN_WIDTH - CHIP_WIDTH) / 2, (screenHeight + CHIP_HEIGHT) / 2, -.01f))

    override fun picture(aspect: Float, layout: Int, ready: Boolean, width: Int, height: Int) {
        controller?.picture(aspect, layout, ready, width, height)
        videoEntity?.setComponent(PanelDimensions(Vector2(SCREEN_WIDTH,SCREEN_WIDTH/aspect)))
        videoEntity?.setComponent(IsdkPanelDimensions(Vector2(SCREEN_WIDTH,SCREEN_WIDTH/aspect)))
        chipEntity?.setComponent(Transform(chipPose(SCREEN_WIDTH/aspect)))
    }

    // The controls panel shows why, and what can be done about it.
    override fun failed() {}

    private fun returnHome(library: Boolean) {
        controller?.session?.detach(this)
        val panel = Intent(this,if(library) MainActivity::class.java else HomePlayerActivity::class.java).setAction(Intent.ACTION_MAIN).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        val pending = PendingIntent.getActivity(this,0,panel,PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        startActivity(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK).putExtra("extra_launch_in_home_pending_intent",pending))
        finish()
    }
    override fun onPause() { controller?.session?.detach(this); super.onPause() }
    override fun onResume() {
        super.onResume()
        val session = controller?.session ?: return
        decoderSurface?.takeIf { it.isValid }?.let { session.attach(this,it,null); session.resumeVideo() }
    }
    override fun onDestroy() {
        controller?.session?.detach(this)
        scope.cancel()
        super.onDestroy()
    }
    private fun packedAspect(session: PlaybackSession): Float {
        val ratio = session.videoWidth().toFloat()/session.videoHeight()
        return when(session.packing()) { 2 -> ratio/2; 4 -> ratio*2; else -> ratio }
    }
}
