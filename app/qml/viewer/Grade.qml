import QtQuick
ShaderEffect {
    id: grade
    required property var source
    property var settings: ({})
    property var lookup: ({})
    property bool peaking: false
    property real aspect:1
    property var knots:settings.curve||[0,64,128,192,255]
    property var bounds:settings.crop||[0,0,1,1]
    property var look:({"Warm Film":[1.09,1,.88,1.06,.9],"Nordic":[.91,1.01,1.09,1.08,.72],
                        "Chrome":[1.04,1,.97,1.23,1.15],"Mono":[1,1,1,1.16,0],
                        "Velvia":[1.02,1.03,1,1.1,1.48],"Faded":[1.06,.99,.95,.79,.76]})[settings.filter]||[1,1,1,1,1]
    property real radians:(settings.angle||0)*Math.PI/180
    property vector4d curve:Qt.vector4d(knots[0]/255,knots[1]/255,knots[2]/255,knots[3]/255)
    property vector4d tone:Qt.vector4d(Math.pow(2,settings.light||0),knots[4]/255,look[4],0)
    property vector4d style:Qt.vector4d(look[0],look[1],look[2],look[3])
    property vector4d rect:Qt.vector4d(bounds[0],bounds[1],bounds[2],bounds[3])
    property vector4d geom:Qt.vector4d(aspect,Math.cos(radians),Math.sin(radians),settings.rotation||0)
    property vector4d params:Qt.vector4d(lookup.n||0,peaking?1:0,1/Math.max(1,source.sourceSize.width),1/Math.max(1,source.sourceSize.height))
    property var atlas:lookup.url?textureImage:source
    Image {id:textureImage;visible:false;source:grade.lookup.url||"";smooth:true}
    fragmentShader:Qt.resolvedUrl("../viewer/Grade.frag.qsb")
    onStatusChanged:if(status===ShaderEffect.Error)console.warn(log)
}
